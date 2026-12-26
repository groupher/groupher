defmodule GroupherServer.Test.Analysis.HourlySnapshotsTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.{Analysis, CMS, Repo}
  alias Analysis.{InteractionSnapshots, Model.InteractionAction, Model.InteractionHour}
  alias Analysis.ArticleInsights.Calendar
  alias CMS.Interactions.Model.InteractionEvent
  alias CMS.Outbox.InteractionDispatcher

  setup do
    {community, article, _, actor} = mock_article(:post)
    start = DateTime.utc_now(:second) |> Calendar.floor(:hour) |> DateTime.add(-8, :hour)

    Repo.update_all(from(a in CMS.Model.Article, where: a.id == ^article.id),
      set: [inserted_at: DateTime.add(start, -1, :hour)]
    )

    %{article: article, community: community, actor: actor, start: start}
  end

  test "有效动作逆序入账、同小时加撤和安静小时仍返回准确末值", ctx do
    {:ok, other} = db_insert(:user)
    emit!(ctx, ctx.actor, :add, 2)
    emit!(ctx, other, :add, 0)
    emit!(ctx, ctx.actor, :remove, 3)
    consume!()

    points = series(ctx, 0, 5)

    assert Enum.map(0..4, &value(points, ctx, &1)) ==
             [complete: 1, complete: 1, complete: 2, complete: 1, complete: 1]

    assert Repo.aggregate(
             from(a in InteractionAction, where: a.article_id == ^ctx.article.id),
             :count
           ) == 3
  end

  test "部分交付和迟到动作只影响对应目标和截止时刻", ctx do
    emit!(ctx, ctx.actor, :add, 0)
    consume!()
    {:ok, other} = db_insert(:user)
    emit!(ctx, other, :add, 2)

    points = series(ctx, 0, 4)
    assert value(points, ctx, 0) == {:complete, 1}
    assert value(points, ctx, 1) == {:complete, 1}
    assert value(points, ctx, 2) == {:partial, nil}
    assert value(points, ctx, 3) == {:partial, nil}

    {_, quiet, _, _} = mock_article(:post)

    Repo.update_all(from(a in CMS.Model.Article, where: a.id == ^quiet.id),
      set: [inserted_at: DateTime.add(ctx.start, -1, :hour)]
    )

    assert {:ok, {unrelated, []}} = InteractionSnapshots.read_series(quiet, range(ctx, 0, 4), nil)
    assert Enum.all?(unrelated, fn {_, p} -> p.status == :complete and p.value == 0 end)

    consume!()
    points = series(ctx, 0, 4)
    assert value(points, ctx, 3) == {:complete, 2}
  end

  test "同事件重放幂等，已确认的身份发生冲突则原子拒绝", ctx do
    source = emit!(ctx, ctx.actor, :add, 1)
    consume!()
    assert {:ok, 0} = Repo.transact_result(fn -> Analysis.record_interactions([source]) end)

    assert {:error, :interaction_action_identity_conflict} =
             Repo.transact_result(fn ->
               Analysis.record_interactions([%{source | action: :remove}])
             end)

    assert %{adds: 1, removes: 0, net: 1} =
             Repo.get_by!(InteractionHour, article_id: ctx.article.id)

    assert Repo.aggregate(
             from(a in InteractionAction, where: a.article_id == ^ctx.article.id),
             :count
           ) == 1
  end

  test "解绑后仍保存稳定文章净值，移除绑定不产生可见分项", ctx do
    {:ok, peer} = mock_community(ctx.actor)
    article = Repo.get!(CMS.Model.Article, ctx.article.id)

    assert {:ok, _} =
             Repo.transact_result(fn ->
               CMS.Articles.BindingPersist.mirror(article, peer, Ecto.UUID.generate())
             end)

    emit!(ctx, ctx.actor, :add, 0)

    assert {:ok, _} =
             Repo.transact_result(fn ->
               CMS.Articles.BindingPersist.unmirror(article, ctx.community, Ecto.UUID.generate())
             end)

    consume!()

    assert value(series(ctx, 0, 2), ctx, 1) == {:complete, 1}

    refute Repo.exists?(
             from(h in Analysis.Model.ArticleHourlyMetric, where: h.article_id == ^ctx.article.id)
           )

    refute Repo.exists?(
             from(p in Analysis.Model.ArticleParticipationHour,
               where: p.article_id == ^ctx.article.id
             )
           )
  end

  test "空数据、删除资源与创建前窗口具有不同状态", ctx do
    assert value(series(ctx, -2, 1), ctx, -2) == {:unknown, nil}
    assert value(series(ctx, 0, 2), ctx, 0) == {:complete, 0}
    missing = %{ctx.article | id: Ecto.UUID.generate()}

    assert {:error, :interaction_statistics_target_missing} =
             InteractionSnapshots.read_series(missing, range(ctx, 0, 1), nil)
  end

  test "累计末值与绑定动作只访问数据库一次，安静小时与无动作行仍完整", ctx do
    emit!(ctx, ctx.actor, :add, 0)
    consume!()

    counts =
      from(h in Analysis.Model.ArticleHourlyMetric,
        where: h.article_id == ^ctx.article.id and h.metric == :upvote_added,
        select: %{
          bucket_started_at: h.bucket_started_at,
          metric: h.metric,
          actor_type: h.actor_type,
          is_authenticated: h.is_authenticated,
          policy_version: h.policy_version,
          value: h.value
        }
      )

    tag = make_ref()
    event = Repo.config()[:telemetry_prefix] ++ [:query]
    :ok = :telemetry.attach(tag, event, &__MODULE__.capture_statement/4, {self(), tag})

    try do
      assert {:ok, {points, [%{metric: :upvote_added, value: 1}]}} =
               InteractionSnapshots.read_series(ctx.article, range(ctx, 0, 3), counts)

      assert value(points, ctx, 0) == {:complete, 1}
      assert value(points, ctx, 2) == {:complete, 1}
      assert_received {^tag, _}
      refute_received {^tag, _}
    after
      :telemetry.detach(tag)
    end
  end

  test "旧小时分批归并到日，迟到动作与重新归档保持累计净值", ctx do
    alias Analysis.Model.{InteractionCheckpoint, InteractionProgress}
    now = DateTime.utc_now(:second)
    day = now |> DateTime.shift(month: -14) |> Calendar.floor(:week)
    next_day = Calendar.shift(day, :day, 1)
    week_end = Calendar.shift(day, :week, 1)
    dimensions = %{article_id: ctx.article.id, type: "upvote", emotion: "fixed"}

    Repo.update_all(from(a in CMS.Model.Article, where: a.id == ^ctx.article.id),
      set: [inserted_at: Calendar.shift(day, :day, -1)]
    )

    Repo.insert!(struct(InteractionProgress, Map.put(dimensions, :published_until, week_end)))

    Repo.insert!(
      struct(
        InteractionCheckpoint,
        Map.merge(dimensions, %{cutoff_at: day, total: 0, generation: 1})
      )
    )

    for hour <- [1, 2] do
      Repo.insert!(
        struct(
          InteractionHour,
          Map.merge(dimensions, %{
            bucket_started_at: DateTime.add(day, hour, :hour),
            adds: 1,
            net: 1
          })
        )
      )
    end

    range = %{from: day, to: next_day, interval: :day}

    assert {:ok, {%{^day => %{status: :complete, value: 2}}, []}} =
             InteractionSnapshots.read_series(ctx.article, range, nil)

    assert {:ok, {count, _}} =
             Repo.transaction(fn -> Analysis.InteractionHistory.compact!(now, 500) end)

    assert count >= 2

    assert %{granularity: "day", adds: 2, net: 2, bucket_started_at: ^day} =
             Repo.get_by!(InteractionHour, article_id: ctx.article.id)

    assert {:ok, {%{^day => %{status: :complete, value: 2}}, []}} =
             InteractionSnapshots.read_series(ctx.article, range, nil)

    source = emit!(ctx, ctx.actor, :add, 0)
    source = Repo.update!(Ecto.Changeset.change(source, occurred_at: DateTime.add(day, 3, :hour)))
    assert {:ok, 1} = Repo.transact_result(fn -> Analysis.record_interactions([source]) end)

    assert {:ok, {count, _}} =
             Repo.transaction(fn -> Analysis.InteractionHistory.compact!(now, 500) end)

    assert count >= 1

    assert %{granularity: "day", adds: 3, net: 3} =
             Repo.get_by!(InteractionHour, article_id: ctx.article.id)

    assert {:ok, 0} = Repo.transact_result(fn -> Analysis.record_interactions([source]) end)

    assert %{granularity: "day", net: 3} =
             Repo.get_by!(InteractionHour, article_id: ctx.article.id)

    assert {:ok, {%{^day => %{status: :partial, value: nil}}, []}} =
             InteractionSnapshots.read_series(ctx.article, range, nil)

    consume!()

    assert %{total: 3} =
             Repo.get_by!(InteractionCheckpoint, article_id: ctx.article.id, cutoff_at: week_end)

    assert {:ok, {%{^day => %{status: :complete, value: 3}}, []}} =
             InteractionSnapshots.read_series(ctx.article, range, nil)
  end

  test "五年窗口保留正确期初锚点，释放已覆盖旧小时与来源已释放的动作", ctx do
    now = DateTime.utc_now(:second)
    floor = Calendar.floor(Analysis.MetricArchive.cutoff(now), :week)
    prior = DateTime.add(floor, -168, :hour)

    Repo.update_all(from(a in CMS.Model.Article, where: a.id == ^ctx.article.id),
      set: [inserted_at: DateTime.add(prior, -2, :hour)]
    )

    alias Analysis.Model.{InteractionCheckpoint, InteractionProgress}
    dimensions = %{article_id: ctx.article.id, type: "upvote", emotion: "fixed"}
    Repo.insert!(struct(InteractionProgress, Map.put(dimensions, :published_until, floor)))

    old =
      Repo.insert!(
        struct(
          InteractionCheckpoint,
          Map.merge(dimensions, %{cutoff_at: prior, total: 1, generation: 1})
        )
      )

    anchor =
      Repo.insert!(
        struct(
          InteractionCheckpoint,
          Map.merge(dimensions, %{cutoff_at: floor, total: 2, generation: 2})
        )
      )

    hour =
      Repo.insert!(
        struct(
          InteractionHour,
          Map.merge(dimensions, %{bucket_started_at: prior, adds: 1, net: 1})
        )
      )

    recent =
      Repo.insert!(
        struct(
          InteractionHour,
          Map.merge(dimensions, %{bucket_started_at: ctx.start, adds: 1, net: 1})
        )
      )

    action =
      Repo.insert!(%InteractionAction{
        event_id: Ecto.UUID.generate(),
        operation_ref: Ecto.UUID.generate(),
        suboperation_ref: "retained-history-fixture",
        article_id: ctx.article.id,
        article_thread: "post",
        target_type: "article",
        target_ref: ctx.article.id,
        type: "upvote",
        emotion: "fixed",
        action: "add",
        fact_ref: "article_upvote/1",
        rule_version: 1,
        occurred_at: prior,
        aggregated_at: now
      })

    assert value(series(ctx, 0, 2), ctx, 1) == {:complete, 3}

    assert {:ok, {count, _}} =
             Repo.transaction(fn -> Analysis.InteractionHistory.prune!(now, 500) end)

    assert count >= 3
    refute Repo.get(InteractionCheckpoint, old.id)
    assert Repo.get(InteractionCheckpoint, anchor.id)
    refute Repo.get(InteractionHour, hour.id)
    assert Repo.get(InteractionHour, recent.id)
    refute Repo.get(InteractionAction, action.event_id)

    assert %{retained_from: ^floor} =
             Repo.get_by!(InteractionProgress, article_id: ctx.article.id)

    assert value(series(ctx, 0, 2), ctx, 1) == {:complete, 3}

    source = emit!(ctx, ctx.actor, :add, 0)
    source = Repo.update!(Ecto.Changeset.change(source, occurred_at: prior))

    assert {:error, :interaction_action_before_retained_history} =
             Repo.transact_result(fn -> Analysis.record_interactions([source]) end)

    assert Repo.get!(InteractionEvent, source.id)
    refute Repo.get(InteractionAction, source.id)
    assert value(series(ctx, 0, 2), ctx, 1) == {:partial, nil}
  end

  def capture_statement(_event, _timing, metadata, {owner, tag}) when owner == self() do
    send(owner, {tag, metadata.result})
  end

  def capture_statement(_event, _timing, _metadata, _config), do: :ok

  defp emit!(ctx, actor, action, hour) do
    command = Ecto.UUID.generate()

    result =
      case action do
        :add -> CMS.Interactions.upvote(ctx.article, actor, command)
        :remove -> CMS.Interactions.undo_upvote(ctx.article, actor, command)
      end

    assert {:ok, _} = result

    receipt =
      Repo.get_by!(CMS.Model.CommandReceipt,
        command_id: command,
        initiator_key: to_string(actor.id)
      )

    event = Repo.get_by!(InteractionEvent, operation_ref: receipt.operation_ref)
    Repo.update!(Ecto.Changeset.change(event, occurred_at: DateTime.add(ctx.start, hour, :hour)))
  end

  defp consume! do
    assert {:ok, _} = InteractionDispatcher.dispatch()
    assert {:ok, _} = CMS.Interactions.Consumers.run(:analysis)
    for _ <- 1..3, do: assert({:ok, _} = Analysis.repair_interactions())
  end

  defp range(ctx, start, ending) do
    %{
      from: DateTime.add(ctx.start, start, :hour),
      to: DateTime.add(ctx.start, ending, :hour),
      interval: :hour
    }
  end

  defp series(ctx, start, ending) do
    assert {:ok, {points, []}} =
             InteractionSnapshots.read_series(ctx.article, range(ctx, start, ending), nil)

    points
  end

  defp value(points, ctx, hour) do
    %{status: status, value: value} = Map.fetch!(points, DateTime.add(ctx.start, hour, :hour))
    {status, value}
  end
end
