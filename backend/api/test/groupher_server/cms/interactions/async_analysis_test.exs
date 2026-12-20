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

  test "有效加撤动作各入账一次，重复交付不增加小时净值或动作次数" do
    {_community, post, _, actor} = mock_article(:post)
    assert {:ok, _} = CMS.Interactions.upvote(post, actor, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Interactions.undo_upvote(post, actor, Ecto.UUID.generate())
    assert {:ok, 2} = InteractionDispatcher.dispatch()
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
    assert {:ok, 3} = InteractionDispatcher.dispatch()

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

    assert {:ok, 1} = InteractionDispatcher.dispatch()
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

    assert {:ok, 1} = InteractionDispatcher.dispatch()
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
