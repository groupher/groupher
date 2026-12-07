defmodule GroupherServer.Test.Analysis.HourlySnapshotsTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query

  alias GroupherServer.{Analysis, CMS}
  alias Analysis.{Aggregator, HourlySnapshots, MetricEvent}
  alias Analysis.Model.{ArticleHourlySnapshot, ArticleUpvoteBaseline}

  setup do
    {community, article, _, _} = mock_article(:post)
    now = DateTime.utc_now(:second)
    current = DateTime.from_unix!(div(DateTime.to_unix(now), 3600) * 3600)
    start = DateTime.add(current, -5, :hour)

    Repo.update_all(from(a in CMS.Model.Article, where: a.id == ^article.id),
      set: [inserted_at: start]
    )

    binding = Repo.get_by!(CMS.Model.ArticleBinding, article_id: article.id)

    %{article: article, community: community, binding: binding, start: start, current: current}
  end

  test "逆序和同秒的版本、安静小时以及迟到修正", ctx do
    before_change = series(ctx, 0, 3)
    assert value(before_change, ctx, 0) == {:complete, 0}
    first = append!(ctx, 0, 43, 101)
    assert value(series(ctx, 1, 2), ctx, 1) == {:partial, nil}
    assert {:ok, 1} = Aggregator.run(1)
    assert value(series(ctx, 1, 2), ctx, 1) == {:complete, 101}
    assert {:ok, :pass} = MetricEvent.append(first)
    append!(ctx, 0, 42, 102)
    append!(ctx, 2, 45, 100)
    assert {:ok, 2} = Aggregator.run(2)
    items = series(ctx, 0, 3)
    assert Enum.map(0..2, &value(items, ctx, &1)) == [complete: 101, complete: 101, complete: 100]

    assert Repo.aggregate(
             from(s in ArticleHourlySnapshot, where: s.article_id == ^ctx.article.id),
             :count
           ) == 2

    append!(ctx, 1, 44, 103)
    assert {:ok, 1} = Aggregator.run(1)
    items = series(ctx, 0, 3)
    assert Enum.map(0..2, &value(items, ctx, &1)) == [complete: 101, complete: 103, complete: 100]
    assert value(series(ctx, 5, 6), ctx, 5) == {:partial, nil}
  end

  test "同一小时分批发布时，较旧事件不能覆盖更高版本，未消费完之前不返回完成值", ctx do
    first = append!(ctx, 0, 42, 102)
    older = append!(ctx, 0, 41, 101)

    Repo.update_all(
      from(e in Analysis.Model.MetricEvent, where: e.operation_id == ^older.operation_id),
      set: [inserted_at: ~U[2000-01-02 00:00:00Z]]
    )

    assert {:ok, 1} = Aggregator.run(1)
    assert Repo.get_by!(ArticleHourlySnapshot, article_id: ctx.article.id).total_after == 102
    assert value(series(ctx, 0, 2), ctx, 1) == {:partial, nil}
    assert {:ok, 1} = Aggregator.run(1)
    assert {:ok, :pass} = MetricEvent.append(first)
    assert value(series(ctx, 0, 2), ctx, 1) == {:complete, 102}
  end

  test "切换前已登记、原始事件已随绑定删除的最高版本不会被新消费的较旧事件覆盖", ctx do
    Repo.insert!(%ArticleHourlySnapshot{
      article_id: ctx.article.id,
      article_type: :post,
      metric: "upvote",
      bucket_started_at: ctx.start,
      candidate_revision: 43,
      candidate_total: 103,
      pending_count: 1
    })

    append!(ctx, 0, 41, 101)
    assert {:ok, 1} = Aggregator.run(1)
    assert value(series(ctx, 0, 2), ctx, 1) == {:complete, 103}
  end

  test "同小时同版本异值回滚小时次数和确认", ctx do
    append!(ctx, 0, 43, 101)
    append!(ctx, 0, 43, 999)
    assert {:error, %RuntimeError{}} = Aggregator.run(2)
    assert value(series(ctx, 0, 1), ctx, 0) == {:partial, nil}
    rows = Repo.all(from(e in Analysis.Model.MetricEvent, where: e.article_id == ^ctx.article.id))
    assert length(rows) == 2
    assert Enum.all?(rows, &(is_nil(&1.aggregated_at) and &1.attempts == 1))

    refute Repo.exists?(
             from(m in Analysis.Model.ArticleHourlyMetric, where: m.article_id == ^ctx.article.id)
           )
  end

  test "更高版本已经发布，后来收到的旧版本仍须与同小时已消费的相同版本一致", ctx do
    append!(ctx, 0, 41, 101)
    append!(ctx, 0, 42, 102)
    assert {:ok, 2} = Aggregator.run(2)

    append!(ctx, 0, 41, 999)
    assert {:error, %RuntimeError{}} = Aggregator.run(1)
    assert Repo.get_by!(ArticleHourlySnapshot, article_id: ctx.article.id).total_after == 102
    assert value(series(ctx, 0, 1), ctx, 0) == {:partial, nil}
  end

  test "旧文章首次观测前未知，较高版本的事件按实际时间生效", ctx do
    baseline =
      Repo.insert!(%ArticleUpvoteBaseline{article_id: ctx.article.id, article_type: :post})

    assert value(series(ctx, 0, 1), ctx, 0) == {:unknown, nil}
    observed = ctx.start |> DateTime.add(1, :hour) |> DateTime.add(20, :minute)

    Repo.update!(
      Ecto.Changeset.change(baseline,
        observed_at: observed,
        total_after: 100,
        interaction_revision: 40
      )
    )

    append!(ctx, 1, 41, 101)
    assert {:ok, 1} = Aggregator.run(1)
    items = series(ctx, 0, 3)
    assert Enum.map(0..2, &value(items, ctx, &1)) == [unknown: nil, complete: 101, complete: 101]
  end

  test "解绑后仍发布整篇末值，已删除绑定不再产生动作或参与分项", ctx do
    attrs = append!(ctx, 0, 41, 101, %{user_id: ctx.community.user_id, fact_id: 1})
    Repo.delete!(ctx.binding)

    event = Repo.get_by!(Analysis.Model.MetricEvent, operation_id: attrs.operation_id)
    assert is_nil(event.binding_id)
    assert event.community_id == ctx.community.id
    assert value(series(ctx, 1, 2), ctx, 1) == {:partial, nil}
    assert {:ok, 1} = Aggregator.run(1)
    assert value(series(ctx, 1, 2), ctx, 1) == {:complete, 101}
    refute Repo.get_by(Analysis.Model.ArticleHourlyMetric, article_id: ctx.article.id)
    refute Repo.get_by(Analysis.Model.ArticleParticipationHour, article_id: ctx.article.id)
  end

  test "社区销毁解绑后仍发布文章末值，物理删除文章清除原始事件与快照", ctx do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)

    article =
      Repo.insert!(%CMS.Model.Article{
        thread: :post,
        author_id: ctx.article.author_id,
        inserted_at: ctx.start
      })

    binding =
      Repo.insert!(%CMS.Model.ArticleBinding{
        article_id: article.id,
        community_id: community.id,
        thread: :post
      })

    site = %{ctx | community: community, article: article, binding: binding}
    attrs = append!(site, 0, 41, 101)

    assert {:ok, _} =
             CMS.Communities.request_destroy(community.id,
               recover_until: DateTime.add(ctx.current, -1, :second),
               operation_ref: Ecto.UUID.generate()
             )

    assert {:ok, _} =
             CMS.Communities.schedule_destroy(community.id, operation_ref: Ecto.UUID.generate())

    assert {:ok, _} = CMS.Communities.destroy(community.id, operation_ref: Ecto.UUID.generate())

    event = Repo.get_by!(Analysis.Model.MetricEvent, operation_id: attrs.operation_id)
    assert is_nil(event.binding_id)
    assert event.community_id == community.id

    assert {:ok, 1} = Aggregator.run(1)
    assert value(series(site, 1, 2), site, 1) == {:complete, 101}
    refute Repo.get_by(Analysis.Model.ArticleHourlyMetric, article_id: article.id)

    Repo.delete!(article)
    refute Repo.get_by(Analysis.Model.MetricEvent, operation_id: attrs.operation_id)
    refute Repo.get_by(ArticleHourlySnapshot, article_id: article.id)
  end

  test "清理保留窗口前的最近基准，避免安静文章回落为零", ctx do
    # 模拟可压缩的同一天，避免运行时刻跨 UTC 午夜破坏夹具前提。
    ctx = %{ctx | start: DateTime.add(Helper.Datetime.beginning_of_day(ctx.current), -1, :day)}

    for {hour, revision, total} <- [{0, 41, 101}, {1, 42, 102}, {3, 43, 103}] do
      append!(ctx, hour, revision, total)
    end

    assert {:ok, 3} = Aggregator.run(3)
    cutoff = DateTime.add(ctx.start, 3, :hour)
    assert HourlySnapshots.prune!(cutoff, 100) >= 1

    refute Repo.exists?(
             from(s in ArticleHourlySnapshot,
               where: s.article_id == ^ctx.article.id and s.bucket_started_at == ^ctx.start
             )
           )

    assert value(series(ctx, 2, 3), ctx, 2) == {:complete, 102}
  end

  test "清理过期原始事件后安静文章仍有期末值，窗口外返回未知", ctx do
    historical = %{ctx | start: ~U[1900-01-01 00:00:00Z]}

    Repo.update_all(from(a in CMS.Model.Article, where: a.id == ^ctx.article.id),
      set: [inserted_at: historical.start]
    )

    append!(historical, 0, 1, 99)
    append!(historical, 1, 2, 100)
    assert {:ok, 2} = Aggregator.run(2)

    cutoff =
      Helper.Datetime.shift(ctx.current,
        months: -Analysis.Config.hourly_metric_retention_months()
      )

    assert Analysis.Maintenance.Persist.delete_metric_event_batch(cutoff, 2) == 2
    assert HourlySnapshots.prune!(cutoff, 2) >= 1

    refute Repo.exists?(
             from(e in Analysis.Model.MetricEvent, where: e.article_id == ^ctx.article.id)
           )

    assert value(series(historical, 0, 2), historical, 1) == {:unknown, nil}
    assert value(series(ctx, 1, 2), ctx, 1) == {:complete, 100}
  end

  test "后台有待办时仍会为旧文章采集 CMS 的实际计数和版本", ctx do
    {_community, old, _, _} = mock_article(:blog)
    Repo.insert!(%ArticleUpvoteBaseline{article_id: old.id, article_type: :blog})
    now = DateTime.utc_now(:second)

    Repo.insert_all(
      CMS.Model.BlogReactionInfo,
      [
        %{
          article_id: old.id,
          upvotes_count: 17,
          interaction_revision: 24,
          inserted_at: now,
          updated_at: now
        }
      ],
      on_conflict: {:replace, [:upvotes_count, :interaction_revision]},
      conflict_target: {:unsafe_fragment, "(article_id) WHERE article_id IS NOT NULL"}
    )

    append!(ctx, 0, 1, 1)
    assert {:ok, processed, true} = Aggregator.drain(1, 1)
    assert processed >= 1

    assert %{observed_at: %DateTime{}, total_after: 17, interaction_revision: 24} =
             Repo.get!(ArticleUpvoteBaseline, old.id)
  end

  test "热点待办只影响该文章，其他文章的已知零值继续发布", ctx do
    {_c, quiet, _, _} = mock_article(:post)

    Repo.update_all(from(a in CMS.Model.Article, where: a.id == ^quiet.id),
      set: [inserted_at: ctx.start]
    )

    for version <- 1..64, do: append!(ctx, 0, version, version)
    points = series(ctx, 0, 3)
    assert Enum.all?(points, fn {_hour, point} -> point.status == :partial end)
    quiet_points = series(%{ctx | article: quiet}, 0, 3)

    assert Enum.all?(quiet_points, fn {_hour, point} ->
             point.status == :complete and point.value == 0
           end)
  end

  test "查询期间文章消失时返回资源错误", ctx do
    missing = %{ctx.article | id: Ecto.UUID.generate()}

    assert {:error, %ErrorCat.Error{reason: :resource_not_found}} =
             HourlySnapshots.series(missing, %{
               from: ctx.start,
               to: DateTime.add(ctx.start, 1, :hour)
             })
  end

  test "基准与快照同版本异值时拒绝发布和查询", ctx do
    Repo.insert!(%ArticleUpvoteBaseline{
      article_id: ctx.article.id,
      article_type: :post,
      observed_at: ctx.start,
      interaction_revision: 7,
      total_after: 50
    })

    append!(ctx, 0, 7, 49)
    assert {:error, %RuntimeError{}} = Aggregator.run(1)

    assert {:error, :conflicting_upvote_snapshot} =
             HourlySnapshots.series(ctx.article, %{
               from: ctx.start,
               to: DateTime.add(ctx.start, 1, :hour)
             })
  end

  test "联合读取动作维度、安静小时、窗口锚点和没有动作行的末值只执行一条语句", ctx do
    append!(ctx, 0, 41, 101)
    append!(ctx, 2, 42, 102)
    append!(ctx, 4, 43, 103)
    append_action!(ctx, 1, :comment_created)
    append_action!(ctx, 2, :comment_created)
    append_action!(ctx, 2, :comment_deleted)
    assert {:ok, 6} = Aggregator.run(6)
    range = %{from: DateTime.add(ctx.start, 1, :hour), to: DateTime.add(ctx.start, 5, :hour)}
    counts_query = comment_counts(ctx)
    expected = Repo.all(counts_query)
    tag = make_ref()
    event = Repo.config()[:telemetry_prefix] ++ [:query]
    :ok = :telemetry.attach(tag, event, &__MODULE__.capture_statement/4, {self(), tag})

    try do
      assert {:ok, {points, counts}} =
               HourlySnapshots.series_with_counts(ctx.article, range, counts_query)

      assert Enum.sort(counts) == Enum.sort(expected)

      assert Enum.map(1..4, &value(points, ctx, &1)) == [
               complete: 101,
               complete: 102,
               complete: 102,
               complete: 103
             ]

      assert_received {^tag, {:ok, %{num_rows: 5}}}
      refute_received {^tag, _}
    after
      :telemetry.detach(tag)
    end
  end

  test "没有快照的文章仍返回动作行，文章已删除则拒绝返回任何行", ctx do
    range = %{from: ctx.start, to: DateTime.add(ctx.start, 2, :hour)}

    assert {:ok, {empty_hours, []}} =
             HourlySnapshots.series_with_counts(ctx.article, range, comment_counts(ctx))

    assert value(empty_hours, ctx, 0) == {:complete, 0}

    append_action!(ctx, 1, :comment_created)
    assert {:ok, 1} = Aggregator.run(1)

    assert {:ok, {points, [%{metric: :comment_created, value: 1}]}} =
             HourlySnapshots.series_with_counts(ctx.article, range, comment_counts(ctx))

    assert value(points, ctx, 1) == {:complete, 0}

    missing = %{ctx.article | id: Ecto.UUID.generate()}

    assert {:error, %ErrorCat.Error{reason: :resource_not_found}} =
             HourlySnapshots.series_with_counts(missing, range, comment_counts(ctx))
  end

  @doc false
  def capture_statement(_event, _timing, metadata, {owner, tag}) when owner == self() do
    send(owner, {tag, metadata.result})
  end

  def capture_statement(_event, _timing, _metadata, _config), do: :ok

  defp comment_counts(ctx) do
    from(c in Analysis.Model.ArticleHourlyMetric,
      where:
        c.article_id == ^ctx.article.id and
          c.binding_id == ^ctx.binding.id and c.metric in [:comment_created, :comment_deleted],
      select: %{
        bucket_started_at: c.bucket_started_at,
        metric: c.metric,
        actor_type: c.actor_type,
        is_authenticated: c.is_authenticated,
        policy_version: c.policy_version,
        value: c.value
      }
    )
  end

  defp append_action!(ctx, hour, metric) do
    assert {:ok, :pass} =
             MetricEvent.append(%{
               operation_id: Ecto.UUID.generate(),
               article_type: :post,
               article_id: ctx.article.id,
               binding_id: ctx.binding.id,
               community_id: ctx.community.id,
               metric: metric,
               occurred_at: DateTime.add(ctx.start, hour, :hour),
               inserted_at: ~U[2000-01-01 00:00:00Z]
             })
  end

  defp series(ctx, first, last) do
    assert {:ok, points} =
             HourlySnapshots.series(ctx.article, %{
               from: DateTime.add(ctx.start, first, :hour),
               to: DateTime.add(ctx.start, last, :hour)
             })

    points
  end

  defp value(points, ctx, hour) do
    point = Map.fetch!(points, DateTime.add(ctx.start, hour, :hour))
    {point.status, point.value}
  end

  defp append!(ctx, hour, revision, total, interaction \\ %{}) do
    attrs = %{
      operation_id: Ecto.UUID.generate(),
      article_type: :post,
      article_id: ctx.article.id,
      binding_id: ctx.binding.id,
      community_id: ctx.community.id,
      metric: :upvote_added,
      total_after: total,
      interaction_revision: revision,
      occurred_at: DateTime.add(ctx.start, hour, :hour),
      inserted_at: ~U[2000-01-01 00:00:00Z]
    }

    attrs = Map.merge(attrs, interaction)
    assert {:ok, :pass} = MetricEvent.append(attrs)
    attrs
  end
end
