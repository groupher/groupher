defmodule GroupherServer.Test.Analysis.ArticleCalendarMetricsTest do
  use GroupherServer.TestMate, async: false
  import Ecto.Query
  alias GroupherServer.{Analysis, CMS}
  alias Analysis.{Aggregator, ArticleInsights, HourlySnapshots, MetricEvent}
  alias Analysis.ArticleInsights.Calendar
  alias Analysis.Model.{ArticleDailyMetric, ArticleHourlyMetric}

  setup do
    {community, article, _, owner} = mock_article(:post)
    first = DateTime.new!(Date.new!(Date.utc_today().year - 2, 1, 1), ~T[00:00:00])

    Repo.update_all(from(a in CMS.Model.Article, where: a.id == ^article.id),
      set: [inserted_at: first]
    )

    # 模拟报表已运行两年，窗口之外仍由保留策略判定为未知。
    Repo.update_all(from(c in "article_metric_coverage", prefix: "cms", where: c.id == 1),
      set: [archive_from: first, emotion_from: first]
    )

    binding = Repo.get_by!(CMS.Model.ArticleBinding, article_id: article.id)

    %{
      article: Repo.get!(CMS.Model.Article, article.id),
      community: community,
      owner: owner,
      binding: binding,
      first: first
    }
  end

  test "UTC 日历限制、闰年和跨 ISO 周年", _ do
    assert Calendar.floor(~U[1969-12-31 23:59:59Z], :hour) == ~U[1969-12-31 23:00:00Z]
    monday = ~U[2025-12-29 00:00:00Z]
    assert Calendar.floor(~U[2026-01-01 06:00:00Z], :week) == monday
    assert Calendar.shift(monday, :week, 1) == ~U[2026-01-05 00:00:00Z]
    assert Calendar.shift(~U[2024-02-01 00:00:00Z], :month, 1) == ~U[2024-03-01 00:00:00Z]

    for {interval, max} <- [hour: 720, day: 366, week: 104, month: 60, year: 5] do
      start = Calendar.floor(monday, interval)

      assert {:ok, range} =
               Calendar.range(
                 from: start,
                 to: Calendar.shift(start, interval, max),
                 interval: interval
               )

      assert length(Calendar.buckets(range)) == max

      assert {:error, :insights_range_too_large} =
               Calendar.range(
                 from: start,
                 to: Calendar.shift(start, interval, max + 1),
                 interval: interval
               )
    end

    assert {:error, :insights_unaligned_range} =
             Calendar.range(interval: :month, from: monday, to: ~U[2026-02-01 00:00:00Z])
  end

  test "小时范围包含与显式时间窗口相交的小时", _ do
    from = ~U[2026-01-01 09:15:00Z]

    assert {:ok, range} = Calendar.range(from: from, to: ~U[2026-01-01 11:30:00Z])

    assert Calendar.buckets(range) ==
             [~U[2026-01-01 09:00:00Z], ~U[2026-01-01 10:00:00Z], ~U[2026-01-01 11:00:00Z]]

    assert {:ok, aligned} = Calendar.range(from: from, to: ~U[2026-01-01 11:00:00Z])
    assert Calendar.buckets(aligned) == [~U[2026-01-01 09:00:00Z], ~U[2026-01-01 10:00:00Z]]
  end

  test "一年按月十二点，独立表情末值、动作分项、小时清理和迟到修正", ctx do
    jan = ctx.first
    feb = Calendar.shift(jan, :month, 1)

    for _ <- 1..8 do
      {:ok, actor} = db_insert(:user)
      emit_interaction!(ctx, actor, jan, :upvote, :add)
    end

    {:ok, heart_a} = db_insert(:user)
    {:ok, heart_b} = db_insert(:user)
    {:ok, beer} = db_insert(:user)
    emit_interaction!(ctx, heart_a, DateTime.add(jan, 1, :hour), :heart, :add)
    emit_interaction!(ctx, heart_b, DateTime.add(jan, 2, :hour), :heart, :add)
    emit_interaction!(ctx, beer, DateTime.add(jan, 3, :hour), :beer, :add)
    emit_interaction!(ctx, heart_a, feb, :heart, :remove)
    consume_interactions!()
    repair_interactions!()

    %{items: items} = trend(ctx, jan, Calendar.shift(jan, :year, 1), :month, "heart")
    assert length(items) == 12

    assert [
             %{
               metrics: %{
                 upvotes_at_end: %{value: 8},
                 emotion_at_end: %{value: 2},
                 emotion_added: %{value: 2}
               }
             },
             %{metrics: %{emotion_at_end: %{value: 1}, emotion_removed: %{value: 1}}} | _
           ] = items

    assert List.last(items).metrics.emotion_at_end.value == 1
    %{items: [beer]} = trend(ctx, jan, feb, :month, "beer")
    assert beer.metrics.emotion_added.value == 1
    assert beer.metrics.emotion_at_end.value == 1
    cutoff = Calendar.shift(feb, :month, 1)
    for _ <- 1..20, do: Analysis.Maintenance.Persist.delete_hourly_metric_batch(cutoff, 100)

    assert Repo.aggregate(
             from(r in ArticleHourlyMetric, where: r.article_id == ^ctx.article.id),
             :count
           ) == 0

    assert Repo.exists?(from(r in ArticleDailyMetric, where: r.article_id == ^ctx.article.id))

    assert Repo.aggregate(
             from(r in Analysis.Model.InteractionHour,
               where:
                 r.article_id == ^ctx.article.id and r.type == "emotion" and r.emotion == "heart"
             ),
             :count
           ) == 3

    assert trend(ctx, jan, Calendar.shift(jan, :year, 1), :month, "heart").items
           |> Enum.map(&values/1) == Enum.map(items, &values/1)

    # 迟到的一月有效动作增加当月及之后的累计末值，动作次数仅归入一月。
    {:ok, late_actor} = db_insert(:user)
    emit_interaction!(ctx, late_actor, DateTime.add(jan, 12, :hour), :heart, :add)
    consume_interactions!()
    repair_interactions!()

    %{items: [corrected, following]} =
      trend(ctx, jan, Calendar.shift(feb, :month, 1), :month, "heart")

    assert values(corrected) == {8, 3, 3, 0}
    assert values(following) == {8, 2, 0, 1}
    Analysis.Maintenance.Persist.delete_hourly_metric_batch(cutoff, 100)
    assert [again | _] = trend(ctx, jan, feb, :month, "heart").items
    assert values(again) == values(corrected)
  end

  test "移入已有日归档后累加各表情维度，文章快照保持一份", ctx do
    other = Map.fetch!(ctx, :article)
    {dst, second, _, _} = mock_article(:post)
    destination = Repo.get_by!(CMS.Model.ArticleBinding, article_id: second.id)
    now = DateTime.utc_now(:second)

    for {binding, community, value} <- [{ctx.binding, ctx.community, 2}, {destination, dst, 3}] do
      Repo.insert!(%ArticleDailyMetric{
        article_id: other.id,
        article_type: :post,
        binding_id: binding.id,
        community_id: community.id,
        bucket_started_at: ctx.first,
        metric: :emotion_added,
        emotion: "heart",
        actor_type: :all,
        is_authenticated: false,
        policy_version: 0,
        value: value,
        inserted_at: now,
        updated_at: now
      })
    end

    assert {:ok, :pass} =
             Analysis.MetricArchive.merge_binding!(ctx.binding.id, destination.id, dst.id)

    assert [%{binding_id: id, value: 5, emotion: "heart"}] =
             Repo.all(from(r in ArticleDailyMetric, where: r.article_id == ^other.id))

    assert id == destination.id
  end

  test "覆盖前的年报与未开始区分类型的表情返回未知", ctx do
    old = Calendar.shift(ctx.first, :year, -8)

    # 即使文章在保留期开始之后才新建，查询过期区间仍明确为不可用。
    %{items: [expired]} = trend(ctx, old, Calendar.shift(old, :year, 1), :year, "heart")
    assert expired.metrics.emotion_added.status == :unknown

    Repo.update_all(from(a in CMS.Model.Article, where: a.id == ^ctx.article.id),
      set: [inserted_at: old]
    )

    old_ctx = %{ctx | article: Repo.get!(CMS.Model.Article, ctx.article.id)}
    %{items: [unavailable]} = trend(old_ctx, old, Calendar.shift(old, :year, 1), :year, "heart")

    assert Enum.all?(unavailable.metrics, fn {_, point} ->
             point.status == :unknown and is_nil(point.value)
           end)

    feb = Calendar.shift(ctx.first, :month, 1)

    Repo.update_all(from(c in "article_metric_coverage", prefix: "cms", where: c.id == 1),
      set: [emotion_from: feb]
    )

    %{items: [first, second]} =
      trend(old_ctx, ctx.first, Calendar.shift(feb, :month, 1), :month, "heart")

    assert first.metrics.emotion_added == %{value: nil, status: :unknown, policy_versions: []}
    assert second.metrics.emotion_added == %{value: 0, policy_versions: []}
  end

  test "旧文章各表情采自同一版本，观测前未知", _ do
    {_community, article, _, _} = mock_article(:blog)
    now = DateTime.utc_now(:second)
    from = Calendar.floor(DateTime.add(now, -2, :hour), :hour)
    range = %{from: from, to: Calendar.shift(from, :hour, 1), interval: :hour}

    Repo.insert!(%Analysis.Model.ArticleEmotionBaseline{
      article_id: article.id,
      article_type: :blog
    })

    for {emotion, count} <- [{"heart", 7}, {"beer", 3}] do
      Repo.insert!(%CMS.Model.BlogEmotionInfo{
        article_id: article.id,
        emotion: emotion,
        users_count: count
      })
    end

    Repo.insert_all(
      CMS.Model.BlogReactionInfo,
      [
        %{article_id: article.id, interaction_revision: 20, inserted_at: now, updated_at: now}
      ],
      on_conflict: {:replace, [:interaction_revision]},
      conflict_target: {:unsafe_fragment, "(article_id) WHERE article_id IS NOT NULL"}
    )

    assert {:ok, {series, []}} =
             HourlySnapshots.read_series(article, range, ["emotion:heart"], nil)

    assert series["emotion:heart"][from].status == :unknown
    assert {:ok, _} = Analysis.EmotionBaselines.observe!(128)

    assert %{
             totals: %{"heart" => 7, "beer" => 3},
             interaction_revision: 20,
             observed_at: %DateTime{}
           } =
             Repo.get!(Analysis.Model.ArticleEmotionBaseline, article.id)
  end

  test "同一观测版本的表情计数冲突时，返回对应的错误", ctx do
    append!(ctx, ctx.first, :emotion_added, 1, 4, "heart")
    assert {:ok, 1} = Aggregator.run(1)

    Repo.insert!(%Analysis.Model.ArticleEmotionBaseline{
      article_id: ctx.article.id,
      article_type: :post,
      observed_at: ctx.first,
      interaction_revision: 1,
      totals: %{"heart" => 9}
    })

    range = %{from: ctx.first, to: Calendar.shift(ctx.first, :month, 1), interval: :month}

    assert {:error, :conflicting_emotion_snapshot} =
             HourlySnapshots.read_series(ctx.article, range, ["emotion:heart"], nil)
  end

  test "新文章两条序列均从零开始，仅已登记的旧序列等待基准", ctx do
    ending = Calendar.floor(DateTime.utc_now(:second), :hour)
    hour = Calendar.shift(ending, :hour, -1)
    range = %{from: hour, to: ending, interval: :hour}
    keys = ["upvote", "emotion:heart"]

    assert {:ok, {new_series, []}} = HourlySnapshots.read_series(ctx.article, range, keys, nil)
    assert %{value: 0, status: :complete} = new_series["upvote"][hour]
    assert %{value: 0, status: :complete} = new_series["emotion:heart"][hour]

    Repo.insert!(%Analysis.Model.ArticleEmotionBaseline{
      article_id: ctx.article.id,
      article_type: :post
    })

    assert {:ok, {pending, []}} = HourlySnapshots.read_series(ctx.article, range, keys, nil)
    assert %{value: 0, status: :complete} = pending["upvote"][hour]
    assert %{value: nil, status: :unknown} = pending["emotion:heart"][hour]
  end

  defp append!(ctx, time, metric, revision, total, emotion) do
    assert {:ok, :pass} =
             MetricEvent.append(%{
               article_id: ctx.article.id,
               article_type: :post,
               binding_id: ctx.binding.id,
               community_id: ctx.community.id,
               operation_id: Ecto.UUID.generate(),
               occurred_at: time,
               inserted_at: ~U[1900-01-01 00:00:00Z],
               metric: metric,
               emotion: emotion,
               interaction_revision: revision,
               total_after: total
             })
  end

  defp emit_interaction!(ctx, actor, time, type, operation) do
    target = Map.put(ctx.article, :community, ctx.community)
    command = Ecto.UUID.generate()

    result =
      case {type, operation} do
        {:upvote, :add} -> CMS.Interactions.upvote(target, actor, command)
        {emotion, :add} -> CMS.Interactions.emotion(target, emotion, actor, command)
        {emotion, :remove} -> CMS.Interactions.undo_emotion(target, emotion, actor, command)
      end

    assert {:ok, _} = result

    receipt =
      Repo.get_by!(CMS.Model.CommandReceipt,
        initiator_key: to_string(actor.id),
        command_id: command
      )

    Repo.update_all(
      from(e in CMS.Interactions.Model.InteractionEvent,
        where: e.operation_ref == ^receipt.operation_ref
      ),
      set: [occurred_at: time]
    )
  end

  defp consume_interactions! do
    assert {:ok, _} = CMS.Outbox.InteractionDispatcher.dispatch()
    assert {:ok, _} = CMS.Interactions.Consumers.run(:analysis)
  end

  defp repair_interactions! do
    for _ <- 1..120, do: assert({:ok, _} = Analysis.repair_interactions())
  end

  defp trend(ctx, first, last, interval, emotion) do
    assert {:ok, result} =
             ArticleInsights.trend(ctx.article, ctx.owner,
               interval: interval,
               from: first,
               to: last,
               emotion: emotion,
               metrics: [:upvotes_at_end, :emotion_at_end, :emotion_added, :emotion_removed],
               community: ctx.community.slug
             )

    result
  end

  defp values(%{metrics: m}) do
    {m.upvotes_at_end.value, m.emotion_at_end.value, m.emotion_added.value,
     m.emotion_removed.value}
  end
end
