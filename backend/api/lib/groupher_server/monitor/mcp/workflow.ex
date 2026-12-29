defmodule GroupherServer.Monitor.Mcp.Workflow do
  @moduledoc """
  持有托管 MCP 调用摘要、全局 Traces 查询及有界清理。

      Worker -> Monitor.Mcp.Workflow -> PostgreSQL -> 平台 Traces、Detector
  """
  import Ecto.Query

  alias GroupherServer.{Monitor, Repo}
  alias Monitor.Periods
  alias Monitor.Mcp.{Feedback, Health, Model.Call, Query}
  alias Helper.ORM.Pagi.CursorCodec

  @retention_days 30
  @default_page_size 50
  @order %{"fields" => ["occurred_at", "call_id"], "direction" => "desc"}
  @surface "monitor:mcp_calls"
  @feedback_surface "monitor:mcp_feedback"

  @doc "保存 Worker 摘要，重复 call_id 保留首次提交。"
  def record(attrs) when is_map(attrs) do
    changeset = Call.changeset(attrs)
    binding = Health.collection_scope(changeset)
    Health.activity(binding)

    result =
      case Repo.insert(changeset, on_conflict: :nothing, conflict_target: :call_id) do
        {:ok, _} -> {:ok, :pass}
        {:error, reason} -> {:error, reason}
      end

    Health.result(result, binding)
  rescue
    error in [DBConnection.ConnectionError, Postgrex.Error] ->
      Health.database_failure(attrs)
      reraise error, __STACKTRACE__
  end

  @doc "读取字段内已授权的 MCP 视图。"
  def view(action, actor, range, facts, filters, opts) do
    viewer = {actor, range, facts}
    {:ok, identity} = Monitor.Findings.Window.identity(range)
    filters = Map.put(filters, :community_id, identity.community_id)

    case action do
      :page -> page(viewer, filters, opts)
      :read -> read(viewer, opts[:call_id], filters)
      :overview -> overview(viewer, filters)
      :feedback -> feedback_page(viewer, filters, opts)
    end
  end

  @doc "在平台权限下按固定窗口翻阅脱敏调用摘要。"
  def page(actor, filters, opts) do
    with {:ok, :pass} <- authorize_view(actor, filters),
         {:ok, first} <- page_size(opts[:first]),
         {:ok, position, previous_window} <- decode_cursor(opts[:after], filters),
         {:ok, window} <- window(filters, previous_window),
         {:ok, periods} <- Periods.boundaries(filters[:periods]),
         query <- Query.scoped(Map.merge(filters, window)),
         groups =
           if(periods, do: Periods.counts(query, Periods.rank(:occurred_at, periods)), else: []),
         rows <- query |> after_position(position) |> batch(first + 1),
         {entries, remaining} <- Enum.split(rows, first),
         {:ok, cursor} <- encode_cursor(List.last(entries), filters, window) do
      {:ok,
       Map.merge(window, %{
         entries: entries,
         groups: groups,
         has_next_page: remaining != [],
         end_cursor: cursor,
         latest_received_at: latest_received(window, filters[:community_id])
       })}
    end
  end

  @doc "汇总固定窗口内已采集调用，并按工具展示同口径指标。"
  def overview(actor, filters) do
    with {:ok, :pass} <- authorize_view(actor, filters),
         {:ok, window} <- window(filters, %{}) do
      sample = Query.scoped(Map.merge(filters, window))

      sample =
        if filters[:tool] do
          sample
        else
          where(sample, [call], call.tool != "find_queries")
        end

      totals =
        sample
        |> group_metrics()
        |> select_merge([call], %{
          distinct_users: count(call.login, :distinct),
          distinct_communities: count(call.community_id, :distinct)
        })
        |> Repo.one()

      tools =
        sample
        |> group_metrics()
        |> group_by([call], call.tool)
        |> order_by([call], asc: call.tool)
        |> select_merge([call], %{tool: call.tool})
        |> Repo.all()

      {:ok,
       Map.merge(
         window,
         Map.merge(totals, %{
           tools: tools,
           latest_received_at: latest_received(window, filters[:community_id])
         })
       )}
    end
  end

  @doc "复用 Traces Overview 同口径的计数与连续 P95，不重复指标公式。"
  def metrics(query), do: {:ok, query |> group_metrics() |> Repo.one()}

  defp group_metrics(query) do
    select(query, [call], %{
      total: count(),
      succeeded: filter(count(), call.result == "success"),
      rejected: filter(count(), call.result == "rejected"),
      failed: filter(count(), call.result == "failed"),
      unavailable: filter(count(), call.result == "unavailable"),
      unknown: filter(count(), call.result == "unknown"),
      p95_duration_ms:
        type(
          fragment("percentile_cont(0.95) WITHIN GROUP (ORDER BY ?)", call.duration_ms),
          :float
        )
    })
  end

  @doc "在固定调用窗口和入库截止点读取平台反馈。"
  def feedback_page(actor, filters, opts) do
    with {:ok, :pass} <- authorize_view(actor, filters),
         {:ok, first} <- page_size(opts[:first]),
         {:ok, position, previous_window} <-
           decode_cursor(opts[:after], filters, @feedback_surface),
         {:ok, window} <- window(filters, previous_window),
         true <- filters[:category] in [nil, "missing_capability"] do
      category = filters[:category] || "missing_capability"
      calls = Query.scoped(Map.merge(filters, window))

      eligible =
        from(call in calls,
          where: call.result == "success" and not is_nil(call.feedback_subject),
          left_join: feedback in Monitor.Mcp.Model.Feedback,
          on:
            feedback.call_id == call.call_id and feedback.category == ^category and
              feedback.inserted_at <= ^window.visible_until
        )

      counts =
        Repo.one(
          from([call, feedback] in eligible,
            select: %{
              eligible_calls: count(call.call_id, :distinct),
              feedback_calls: count(feedback.call_id, :distinct)
            }
          )
        )

      rows =
        eligible
        |> after_position(position)
        |> where([_call, feedback], not is_nil(feedback.call_id))
        |> order_by([call], desc: call.occurred_at, desc: call.call_id)
        |> limit(^(first + 1))
        |> select([call, feedback], %{
          call_id: call.call_id,
          tool: call.tool,
          occurred_at: call.occurred_at,
          category: feedback.category
        })
        |> Repo.all()

      {entries, remaining} = Enum.split(rows, first)

      with {:ok, cursor} <- encode_cursor(List.last(entries), filters, window, @feedback_surface) do
        {:ok,
         window
         |> Map.merge(counts)
         |> Map.merge(%{entries: entries, has_next_page: remaining != [], end_cursor: cursor})}
      end
    else
      false -> {:error, :invalid_mcp_call_filter}
      error -> error
    end
  end

  defp latest_received(window, community_id) do
    Call
    |> filter_community(community_id)
    |> where(
      [call],
      call.environment == ^Monitor.Findings.Window.environment() and
        call.occurred_at >= ^window.retained_after and call.inserted_at <= ^window.visible_until
    )
    |> order_by([call], desc: call.inserted_at)
    |> limit(1)
    |> select([call], call.inserted_at)
    |> Repo.one()
  end

  defp filter_community(query, nil), do: query
  defp filter_community(query, id), do: where(query, [call], call.community_id == ^id)

  @doc "在相同平台权限和筛选下读取一条调用。"
  def read(actor, call_id, filters) do
    with {:ok, :pass} <- authorize_view(actor, filters),
         {:ok, call_id} <- public_id(call_id),
         {:ok, window} <- window(filters, %{}) do
      query =
        filters
        |> Map.merge(window)
        |> Query.scoped()
        |> where([call], call.call_id == ^call_id)

      {:ok, Repo.one(query)}
    end
  end

  @doc "分批删除已超出明细留存期的调用。"
  def prune(%DateTime{} = cutoff, limit) when is_integer(limit) and limit in 1..10_000 do
    pending =
      from(call in Call,
        where:
          call.environment == ^Monitor.Findings.Window.environment() and
            call.occurred_at < ^cutoff,
        order_by: [asc: call.occurred_at, asc: call.call_id],
        limit: ^limit,
        select: call.call_id
      )

    {removed, _} =
      Repo.delete_all(from(call in Call, where: call.call_id in subquery(pending)))

    quota_cutoff = DateTime.add(DateTime.utc_now(:second), -2, :day)

    with {:ok, :pass} <- Feedback.prune(quota_cutoff, limit) do
      {:ok, %{removed: removed, more?: removed == limit}}
    end
  end

  defp authorize_view({actor, range, facts}, filters) do
    with {:ok, :pass} <- Monitor.Gate.read_access(actor, range, "mcp", facts) do
      Monitor.Gate.logs_user_access(actor, range, facts, filters[:login])
    end
  end

  defp authorize_view(actor, filters) do
    with {:ok, facts} <- Monitor.Gate.mcp_read_facts(actor) do
      Monitor.Gate.logs_user_access(actor, :global, facts, filters[:login])
    end
  end

  @doc "用请求当前身份检查平台 MCP Insights 全局授权。"
  def authorize({actor, range, facts}) do
    Monitor.Gate.read_access(actor, range, "mcp", facts)
  end

  def authorize(actor) do
    with {:ok, _facts} <- Monitor.Gate.mcp_read_facts(actor), do: {:ok, :pass}
  end

  defp batch(query, limit) do
    Repo.all(
      from(call in query, order_by: [desc: call.occurred_at, desc: call.call_id], limit: ^limit)
    )
  end

  defp page_size(nil), do: {:ok, @default_page_size}
  defp page_size(size) when is_integer(size) and size in 1..100, do: {:ok, size}
  defp page_size(_), do: {:error, :invalid_mcp_call_filter}

  defp public_id(value) when is_binary(value) and byte_size(value) == 36 do
    case Ecto.UUID.cast(value) do
      {:ok, id} -> {:ok, id}
      :error -> {:error, :invalid_mcp_call_filter}
    end
  end

  defp public_id(_), do: {:error, :invalid_mcp_call_filter}

  defp window(filters, cursor) do
    now = DateTime.utc_now()
    retained = DateTime.add(now, -@retention_days, :day)
    rows = Map.merge(cursor, Map.reject(filters, fn {_, item} -> is_nil(item) end))
    days = rows[:window_days] || @retention_days
    end_at = rows[:window_end] || now
    start_at = rows[:window_start] || relative_start(end_at, days)
    visible_until = rows[:visible_until] || now

    if match?(%DateTime{}, start_at) and match?(%DateTime{}, end_at) and
         match?(%DateTime{}, visible_until) and
         valid_window?(filters, cursor) and
         DateTime.compare(start_at, end_at) == :lt and
         DateTime.compare(end_at, now) != :gt and
         DateTime.compare(visible_until, now) != :gt do
      {:ok,
       %{
         window_start: start_at,
         window_end: end_at,
         visible_until: visible_until,
         retained_after: retained
       }}
    else
      {:error, :invalid_mcp_call_filter}
    end
  end

  defp relative_start(%DateTime{} = last, days) when days in 1..@retention_days do
    DateTime.add(last, -days, :day)
  end

  defp relative_start(_, _), do: nil

  defp valid_window?(_filters, cursor) when map_size(cursor) == 0, do: true

  defp valid_window?(filters, cursor) do
    Enum.all?(cursor, fn {key, date} ->
      is_nil(filters[key]) or DateTime.compare(date, filters[key]) == :eq
    end)
  end

  defp after_position(query, nil), do: query

  defp after_position(query, {time, id}) do
    where(
      query,
      [call],
      call.occurred_at < ^time or (call.occurred_at == ^time and call.call_id < ^id)
    )
  end

  defp encode_cursor(call, filters, window, surface \\ @surface)

  defp encode_cursor(nil, _filters, _window, _surface), do: {:ok, nil}

  defp encode_cursor(call, filters, window, surface) do
    cursor =
      Jason.encode!([
        call.call_id,
        DateTime.to_iso8601(call.occurred_at),
        DateTime.to_iso8601(window.window_start),
        DateTime.to_iso8601(window.window_end),
        DateTime.to_iso8601(window.visible_until)
      ])

    CursorCodec.encode(%{
      cursor: cursor,
      surface: surface,
      order: @order,
      fingerprint: Query.fingerprint(filters)
    })
  end

  defp decode_cursor(cursor, filters, surface \\ @surface)

  defp decode_cursor(nil, _filters, _surface), do: {:ok, nil, %{}}

  defp decode_cursor(cursor, filters, surface) do
    with {:ok, %{cursor: data}} <-
           CursorCodec.decode(cursor,
             surface: surface,
             order: @order,
             fingerprint: Query.fingerprint(filters)
           ),
         {:ok, [id, time, start_at, end_at, visible_until]} <- Jason.decode(data),
         {:ok, id} <- public_id(id),
         {:ok, time, _} <- DateTime.from_iso8601(time),
         {:ok, start_at, _} <- DateTime.from_iso8601(start_at),
         {:ok, end_at, _} <- DateTime.from_iso8601(end_at),
         {:ok, visible_until, _} <- DateTime.from_iso8601(visible_until) do
      {:ok, {time, id},
       %{window_start: start_at, window_end: end_at, visible_until: visible_until}}
    else
      _ -> {:error, :invalid_mcp_call_filter}
    end
  end
end
