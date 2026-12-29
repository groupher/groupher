defmodule GroupherServer.Monitor.API.Measurement do
  @moduledoc """
  直接汇总 API 合格样本，不把每日 P95 平均或把决定混进请求量。

      同范围原始行 -> 单次聚合 -> 请求指标 / 分阶段决定
  """
  require GroupherServer.Monitor.API.Eligibility
  import Ecto.Query
  alias GroupherServer.{Monitor, Repo}
  alias Monitor.API.Eligibility

  @doc "请求总体和有效耗时分位共用一次聚合；慢阈值严格大于。"
  def requests(query, slow_threshold_ms)
      when is_integer(slow_threshold_ms) and slow_threshold_ms >= 0 do
    {:ok, query |> request_metrics(slow_threshold_ms) |> Repo.one()}
  end

  @doc "返回共享请求聚合，供桶和受控 SQL 计划使用。"
  def request_metrics(query, slow_threshold_ms) do
    select(query, [r], %{
      total: count(),
      http_samples: filter(count(), Eligibility.http_sample(r)),
      server_errors: filter(count(), r.status >= 500 and r.status <= 599),
      execution_samples: filter(count(), Eligibility.execution_sample(r)),
      execution_failures: filter(count(), Eligibility.execution_failure(r)),
      succeeded: filter(count(), r.execution_status == "succeeded"),
      partial_failed: filter(count(), r.execution_status == "partial_failed"),
      failed: filter(count(), r.execution_status == "failed"),
      not_executed: filter(count(), r.execution_status == "not_executed"),
      unknown: filter(count(), is_nil(r.execution_status) or r.execution_status == "unknown"),
      execution_unknown_samples:
        filter(
          count(),
          r.status >= 100 and r.status < 500 and
            (is_nil(r.execution_status) or r.execution_status == "unknown")
        ),
      duration_samples: filter(count(), Eligibility.duration_sample(r)),
      slow_requests:
        filter(count(), Eligibility.duration_sample(r) and r.duration_ms > ^slow_threshold_ms),
      legacy_completed: filter(count(), is_nil(r.completed_at)),
      incomplete_access: filter(count(), r.access_complete == false and r.root_field_count > 0),
      p95_duration_ms:
        type(
          filter(
            fragment("percentile_cont(0.95) WITHIN GROUP (ORDER BY ?)", r.duration_ms),
            Eligibility.duration_sample(r)
          ),
          :float
        )
    })
  end

  @doc "按已验证的桶一次聚合全部请求，P95 仍直接计算各桶有效样本。"
  def request_buckets(_, [], _), do: {:ok, %{}}

  def request_buckets(query, buckets, threshold) do
    fields = [
      :status,
      :duration_ms,
      :execution_status,
      :completed_at,
      :access_complete,
      :root_field_count
    ]

    rank = Monitor.API.Buckets.rank(:requests, buckets)
    rows = query |> select([r], map(r, ^fields)) |> select_merge(^%{bucket_rank: rank})

    result =
      from(r in subquery(rows), group_by: r.bucket_rank)
      |> request_metrics(threshold)
      |> select_merge([r], %{bucket_rank: r.bucket_rank})
      |> Repo.all()

    {:ok, Map.new(result, &{&1.bucket_rank, &1})}
  end

  @doc "空桶只提供已观测计数形状，可用性仍由覆盖资格独立判断。"
  def empty_requests do
    keys =
      ~w(total http_samples server_errors execution_samples execution_failures succeeded partial_failed failed not_executed unknown execution_unknown_samples duration_samples slow_requests legacy_completed incomplete_access)a

    Map.new(keys, &{&1, 0}) |> Map.put(:p95_duration_ms, nil)
  end

  @doc "决定按自身身份、阶段和 action 聚合；未知阶段单列。"
  def decisions(query) do
    rows =
      query
      |> decision_metrics()
      |> Repo.all()

    {:ok, rows}
  end

  defp decision_metrics(query) do
    query
    |> group_by([r], [r.stage, r.action])
    |> select([r], %{
      stage: r.stage,
      action: r.action,
      total: count(),
      allowed: filter(count(), r.result == "allow"),
      denied: filter(count(), r.result == "deny"),
      authorization_samples: filter(count(), Eligibility.authorization_sample(r)),
      authorization_denied:
        filter(count(), Eligibility.authorization_sample(r) and r.result == "deny")
    })
  end

  @doc "决定桶复用相同阶段资格与 action 聚合。"
  def decision_buckets(_, []), do: {:ok, %{}}

  def decision_buckets(query, buckets) do
    fields = [:mode, :stage, :action, :result]
    rank = Monitor.API.Buckets.rank(:decisions, buckets)
    rows = query |> select([r], map(r, ^fields)) |> select_merge(^%{bucket_rank: rank})

    result =
      from(r in subquery(rows), group_by: r.bucket_rank)
      |> decision_metrics()
      |> select_merge([r], %{bucket_rank: r.bucket_rank})
      |> Repo.all()

    {:ok, Enum.group_by(result, & &1.bucket_rank)}
  end

  @doc "窗口截止时未完成或准入不完整的行按相同桶聚合，不逐桶发起查询。"
  def gaps(range, filters, snapshot, buckets \\ [], user_id \\ nil) do
    query =
      from(r in Monitor.API.Model.Request,
        where: r.environment == ^Monitor.Findings.Window.environment(),
        where:
          r.occurred_at >= type(^snapshot.retained_after, :utc_datetime_usec) and
            r.occurred_at < type(^snapshot.visible_until, :utc_datetime_usec)
      )

    query =
      case range do
        :global -> query
        {:community, id} -> where(query, [r], r.community_id == ^id)
      end

    query =
      query
      |> Monitor.API.Query.window(:requests, filters)
      |> Monitor.API.Filter.restrict(Map.take(filters, [:request_id, :credential_id]))
      |> Monitor.API.Query.user(user_id)

    if buckets == [] do
      {:ok, %{total: Repo.one(gap_metrics(query, snapshot)), buckets: %{}}}
    else
      rank = Monitor.API.Buckets.rank(:requests, buckets)
      fields = [:status, :completed_at, :access_complete, :root_field_count]
      rows = query |> select([r], map(r, ^fields)) |> select_merge(^%{bucket_rank: rank})

      result =
        from(r in subquery(rows), group_by: r.bucket_rank)
        |> gap_metrics(snapshot)
        |> select_merge([r], %{bucket_rank: r.bucket_rank})
        |> Repo.all()

      total =
        Enum.reduce(result, %{pending: 0, incomplete_access: 0}, fn row, acc ->
          %{
            pending: acc.pending + row.pending,
            incomplete_access: acc.incomplete_access + row.incomplete_access
          }
        end)

      {:ok, %{total: total, buckets: Map.new(result, &{&1.bucket_rank, &1})}}
    end
  end

  defp gap_metrics(query, snapshot) do
    select(query, [r], %{
      pending:
        filter(
          count(),
          is_nil(r.status) or r.completed_at >= type(^snapshot.visible_until, :utc_datetime_usec)
        ),
      incomplete_access: filter(count(), r.access_complete == false and r.root_field_count > 0)
    })
  end
end
