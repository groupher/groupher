defmodule GroupherServer.Test.CMS.Interactions.AsyncAnalysisTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.{Analysis, CMS, Repo}

  alias Analysis.Model.{
    ArticleHourlyMetric,
    InteractionAction,
    InteractionHour,
    InteractionProgress
  }

  alias CMS.Interactions.Consumers.Analysis, as: Consumer
  alias CMS.Interactions.Model.ConsumerTodo
  alias CMS.Outbox.InteractionDispatcher

  test "同批修正多个目标时各自保留周检查点和当前周覆盖边界" do
    {community, historical, _, actor} = mock_article(:post)
    {_, current, _, _} = mock_article(:post, community, actor)
    now = DateTime.utc_now(:second)
    week = Analysis.ArticleInsights.Calendar.floor(now, :week)

    for post <- [historical, current] do
      assert {:ok, _} = CMS.Interactions.upvote(post, actor, Ecto.UUID.generate())
    end

    assert {1, _} =
             Repo.update_all(
               from(e in CMS.Interactions.Model.InteractionEvent,
                 where: e.article_ref == ^historical.id and e.action == :add
               ),
               set: [occurred_at: DateTime.add(week, -1, :hour)]
             )

    assert {:ok, _} = InteractionDispatcher.dispatch()
    assert {:ok, _} = Consumer.run()

    for post <- [historical, current] do
      assert %{published_until: ^week, dirty_from: nil} =
               Repo.get_by!(InteractionProgress, article_id: post.id)
    end

    assert %{cutoff_at: ^week, total: 1} =
             Repo.get_by!(Analysis.Model.InteractionCheckpoint, article_id: historical.id)

    refute Repo.exists?(
             from(c in Analysis.Model.InteractionCheckpoint, where: c.article_id == ^current.id)
           )
  end

  test "有效加撤动作各入账一次，重复交付不增加小时净值或动作次数" do
    {_community, post, _, actor} = mock_article(:post)
    assert {:ok, _} = CMS.Interactions.upvote(post, actor, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Interactions.undo_upvote(post, actor, Ecto.UUID.generate())
    assert {:ok, count} = InteractionDispatcher.dispatch()
    assert count >= 2
    assert {:ok, _} = Consumer.run()

    rows = Repo.all(from(a in InteractionAction, where: a.article_id == ^post.id))
    assert length(rows) == 2
    assert Enum.sort(Enum.map(rows, & &1.action)) == ["add", "remove"]

    assert [%{adds: 1, removes: 1, net: 0}] =
             Repo.all(from(h in InteractionHour, where: h.article_id == ^post.id))

    assert %{published_until: %DateTime{}, generation: 1} =
             Repo.get_by!(InteractionProgress, article_id: post.id)

    assert [upvote_added: 1, upvote_removed: 1] ==
             Repo.all(
               from(h in ArticleHourlyMetric,
                 where: h.article_id == ^post.id and h.metric in [:upvote_added, :upvote_removed],
                 order_by: h.metric,
                 select: {h.metric, h.value}
               )
             )
             |> Enum.sort()

    assert {2, _} =
             Repo.update_all(
               from(t in ConsumerTodo,
                 where: t.target_ref == ^post.id and t.consumer == "analysis"
               ),
               set: [status: :pending]
             )

    assert {:ok, _} = Consumer.run()

    assert 2 ==
             Repo.aggregate(from(a in InteractionAction, where: a.article_id == ^post.id), :count)

    assert [%{adds: 1, removes: 1, net: 0}] =
             Repo.all(from(h in InteractionHour, where: h.article_id == ^post.id))
  end

  test "账号在消费前脱离仍保留匿名历史，旧任务不能重建可识别成员" do
    {_community, post, _, _owner} = mock_article(:post)
    {:ok, actor} = db_insert(:user)
    assert {:ok, _} = CMS.Interactions.upvote(post, actor, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Interactions.undo_upvote(post, actor, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Interactions.upvote(post, actor, Ecto.UUID.generate())
    assert {:ok, count} = InteractionDispatcher.dispatch()
    assert count >= 3

    assert {:ok, :pass} = Analysis.Participation.detach_account(actor.id)
    assert {:ok, :pass} = Analysis.Participation.detach_account(actor.id)
    assert {:ok, _} = Consumer.run()
    assert {:ok, _} = CMS.Interactions.Projection.AsyncStats.run()
    assert {:ok, _} = CMS.Interactions.MemberPreviews.AsyncPreview.run()

    participant = Repo.get_by!(Analysis.Model.ArticleParticipant, article_id: post.id)
    assert is_nil(participant.user_id)
    assert is_nil(participant.listing_ref)
    assert participant.detached_at
    assert participant.counted

    actions = Repo.all(from(a in InteractionAction, where: a.article_id == ^post.id))
    assert length(actions) == 3
    assert Enum.all?(actions, &(&1.participant_key == participant.id))

    assert %{upvotes_count: 0, viewer_has_upvoted: false} =
             CMS.Interactions.viewer_state(post, actor)

    events =
      Repo.all(
        from(e in CMS.Interactions.Model.InteractionEvent, where: e.article_ref == ^post.id)
      )

    assert Enum.all?(events, &(is_nil(&1.identity_ref) and &1.participant_ref == participant.id))
  end

  for timing <- [:before_merge, :after_merge] do
    test "绑定合并 #{timing} 消费，冻结动作保留且分项仅入目标一次" do
      {source, post, _, owner} = mock_article(:post)
      {:ok, destination} = mock_community(owner)
      {:ok, actor} = db_insert(:user)
      article = Repo.get!(CMS.Model.Article, post.id)

      assert {:ok, _} =
               Repo.transact_result(fn ->
                 CMS.Articles.BindingPersist.mirror(article, destination, Ecto.UUID.generate())
               end)

      old_binding =
        Repo.get_by!(CMS.Model.ArticleBinding, article_id: post.id, community_id: source.id)

      new_binding =
        Repo.get_by!(CMS.Model.ArticleBinding, article_id: post.id, community_id: destination.id)

      assert {:ok, _} = CMS.Interactions.upvote(post, actor, Ecto.UUID.generate())
      assert {:ok, _} = InteractionDispatcher.dispatch()

      if unquote(timing) == :before_merge, do: assert({:ok, _} = Consumer.run())

      assert {:ok, _} =
               Repo.transact_result(fn ->
                 CMS.Articles.BindingPersist.move(
                   article,
                   source,
                   destination,
                   Ecto.UUID.generate()
                 )
               end)

      assert {:ok, _} = Consumer.run()
      assert {:ok, _} = Consumer.run()

      assert %{binding_ref: ref, community_ref: community_ref} =
               Repo.get_by!(InteractionAction, article_id: post.id)

      assert ref == old_binding.id
      assert community_ref == source.id
      assert %{adds: 1, net: 1} = Repo.get_by!(InteractionHour, article_id: post.id)

      assert [{binding_id, community_id, 1}] =
               Repo.all(
                 from(h in ArticleHourlyMetric,
                   where: h.article_id == ^post.id and h.metric == :upvote_added,
                   select: {h.binding_id, h.community_id, h.value}
                 )
               )

      assert binding_id == new_binding.id
      assert community_id == destination.id
      refute Repo.get(CMS.Model.ArticleBinding, old_binding.id)
    end
  end

  test "绑定移动至未绑定社区，延迟动作按当前归属入账" do
    {source, post, _, owner} = mock_article(:post)
    {:ok, destination} = mock_community(owner)
    {:ok, actor} = db_insert(:user)
    article = Repo.get!(CMS.Model.Article, post.id)

    original =
      Repo.get_by!(CMS.Model.ArticleBinding, article_id: post.id, community_id: source.id)

    assert {:ok, _} = CMS.Interactions.upvote(post, actor, Ecto.UUID.generate())
    assert {:ok, _} = InteractionDispatcher.dispatch()

    assert {:ok, _} =
             Repo.transact_result(fn ->
               CMS.Articles.BindingPersist.move(
                 article,
                 source,
                 destination,
                 Ecto.UUID.generate()
               )
             end)

    assert {:ok, _} = Consumer.run()

    assert %{binding_ref: ref, community_ref: original_community} =
             Repo.get_by!(InteractionAction, article_id: post.id)

    assert ref == original.id and original_community == source.id

    assert %{community_id: current_community, value: 1} =
             Repo.get_by!(ArticleHourlyMetric,
               article_id: post.id,
               binding_id: original.id,
               metric: :upvote_added
             )

    assert current_community == destination.id
  end

  test "Article 永久删除清除已入账数据且延迟来源不能重新创建 Analysis" do
    {_community, post, _, owner} = mock_article(:post)
    {:ok, other} = db_insert(:user)
    assert {:ok, _} = CMS.Interactions.upvote(post, owner, Ecto.UUID.generate())
    assert {:ok, _} = InteractionDispatcher.dispatch()
    assert {:ok, _} = Consumer.run()
    assert {:ok, _} = CMS.Interactions.Projection.AsyncStats.publish([post.id])
    assert {:ok, _} = CMS.Interactions.MemberPreviews.run()
    assert Repo.get_by!(InteractionAction, article_id: post.id)
    assert Repo.get_by!(InteractionHour, article_id: post.id)
    assert Repo.get_by!(InteractionProgress, article_id: post.id)

    assert {:ok, _} = CMS.Interactions.upvote(post, other, Ecto.UUID.generate())

    source =
      Repo.get_by!(CMS.Interactions.Model.InteractionEvent,
        article_ref: post.id,
        identity_ref: other.id
      )

    assert source.wakeup_pending

    assert {:ok, item} = CMS.Articles.trash(post, owner)
    assert {:ok, %{done: true}} = CMS.Articles.permanently_delete_trashed(item.hash_id, owner)
    refute Repo.get(CMS.Model.Article, post.id)

    for model <- [
          InteractionAction,
          InteractionHour,
          InteractionProgress,
          Analysis.Model.InteractionCheckpoint
        ] do
      refute Repo.exists?(from(row in model, where: row.article_id == ^post.id))
    end

    assert {:ok, _} = InteractionDispatcher.dispatch()
    assert {:ok, _} = Consumer.run()
    assert {:ok, _} = CMS.Interactions.Projection.AsyncStats.run()
    assert {:ok, _} = CMS.Interactions.MemberPreviews.run()

    assert %{status: :terminated} =
             Repo.get_by!(ConsumerTodo, event_id: source.id, consumer: "analysis")

    refute Repo.exists?(from(a in InteractionAction, where: a.article_id == ^post.id))
    refute Repo.exists?(from(h in InteractionHour, where: h.article_id == ^post.id))
    refute Repo.exists?(from(p in InteractionProgress, where: p.article_id == ^post.id))

    refute Repo.exists?(
             from(s in CMS.Interactions.Model.ReactionStats, where: s.article_id == ^post.id)
           )

    refute Repo.exists?(
             from(p in CMS.Interactions.Model.MemberPreview, where: p.article_id == ^post.id)
           )
  end

  test "动作已入账但上周累计检查点尚未修正，末值保持 partial" do
    {_community, post, _, actor} = mock_article(:post)
    week = Analysis.ArticleInsights.Calendar.floor(DateTime.utc_now(:second), :week)
    old = DateTime.add(week, -3, :hour)

    Repo.update_all(from(a in CMS.Model.Article, where: a.id == ^post.id),
      set: [inserted_at: old]
    )

    assert {:ok, _} = CMS.Interactions.upvote(post, actor, Ecto.UUID.generate())
    event_schema = CMS.Interactions.Model.InteractionEvent

    Repo.update_all(from(e in event_schema, where: e.article_ref == ^post.id),
      set: [occurred_at: DateTime.add(old, 1, :hour)]
    )

    assert {:ok, _} = InteractionDispatcher.dispatch()
    assert {:ok, _} = Consumer.run()
    assert {:ok, _} = Analysis.repair_interactions()

    bucket = DateTime.add(week, -1, :hour)
    range = %{from: bucket, to: week, interval: :hour}
    assert {:ok, {series, []}} = Analysis.InteractionSnapshots.read_series(post, range, nil)
    assert %{status: :complete, value: 1} = series[bucket]

    assert {:ok, _} = CMS.Interactions.undo_upvote(post, actor, Ecto.UUID.generate())
    event = Repo.get_by!(event_schema, article_ref: post.id, action: :remove)
    event = Repo.update!(Ecto.Changeset.change(event, occurred_at: DateTime.add(old, 2, :hour)))
    assert {:ok, _} = InteractionDispatcher.dispatch()

    # The production consumer records and confirms before its separate checkpoint repair.
    assert {:ok, claims} = CMS.Outbox.InteractionQueue.claim("analysis")
    claim = Enum.find(claims, &(&1.event_id == event.id))
    assert claim

    assert {:ok, 1} =
             Repo.transact_result(fn ->
               with {:ok, [current]} <- CMS.Outbox.InteractionQueue.lock_batch([claim]),
                    {:ok, 1} <- Analysis.record_interactions([event]) do
                 CMS.Outbox.InteractionQueue.confirm_batch([current], :done)
               end
             end)

    assert {:ok, {series, []}} = Analysis.InteractionSnapshots.read_series(post, range, nil)
    assert %{status: :partial, value: nil} = series[bucket]
    assert {:ok, _} = Analysis.repair_interactions()
    assert {:ok, {series, []}} = Analysis.InteractionSnapshots.read_series(post, range, nil)
    assert %{status: :complete, value: 0} = series[bucket]
  end

  test "迟到动作使旧周检查点失效并在无新输入时分段重建" do
    {_community, post, _, actor} = mock_article(:post)
    old = DateTime.utc_now(:second) |> DateTime.add(-20, :day)

    Repo.update_all(from(a in CMS.Model.Article, where: a.id == ^post.id),
      set: [inserted_at: old]
    )

    assert {:ok, _} = CMS.Interactions.upvote(post, actor, Ecto.UUID.generate())
    event = Repo.get_by!(CMS.Interactions.Model.InteractionEvent, stable_target_ref: post.id)
    occurred = DateTime.add(old, 1, :hour)

    Repo.update_all(from(e in CMS.Interactions.Model.InteractionEvent, where: e.id == ^event.id),
      set: [occurred_at: occurred]
    )

    assert {:ok, count} = InteractionDispatcher.dispatch()
    assert count >= 1
    assert {:ok, _} = Consumer.run()
    for _ <- 1..4, do: assert({:ok, _} = Analysis.repair_interactions())

    checkpoint = Analysis.Model.InteractionCheckpoint

    before =
      Repo.all(from(c in checkpoint, where: c.article_id == ^post.id, order_by: c.cutoff_at))

    assert length(before) >= 2 and Enum.all?(before, &(&1.total == 1))
    assert {:ok, _} = CMS.Interactions.undo_upvote(post, actor, Ecto.UUID.generate())

    Repo.update_all(
      from(e in CMS.Interactions.Model.InteractionEvent,
        where: e.stable_target_ref == ^post.id and e.action == :remove
      ),
      set: [occurred_at: DateTime.add(occurred, 1, :hour)]
    )

    assert {:ok, count} = InteractionDispatcher.dispatch()
    assert count >= 1
    assert {:ok, _} = Consumer.run()
    for _ <- 1..4, do: assert({:ok, _} = Analysis.repair_interactions())

    after_repair =
      Repo.all(from(c in checkpoint, where: c.article_id == ^post.id, order_by: c.cutoff_at))

    assert length(before) == length(after_repair)
    assert Enum.all?(after_repair, &(&1.total == 0))
    from = Analysis.ArticleInsights.Calendar.floor(occurred, :hour)
    range = %{from: from, to: DateTime.add(from, 3, :hour), interval: :hour}
    assert {:ok, {series, []}} = Analysis.InteractionSnapshots.read_series(post, range, nil)
    assert %{value: 1, status: :complete} = series[from]
    assert %{value: 0, status: :complete} = series[DateTime.add(from, 1, :hour)]
    assert %{dirty_from: nil} = Repo.get_by!(InteractionProgress, article_id: post.id)
  end
end
