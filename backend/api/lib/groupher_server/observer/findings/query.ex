defmodule GroupherServer.Observer.Findings.Query do
  @moduledoc """
  查询单个已授权范围的发现，并使用稳定排序键翻页。

      Authorized scope -> sorted Findings query -> current page
  """

  import Ecto.Query

  alias GroupherServer.{Observer, Repo}
  alias Observer.{Gate, Periods}
  alias Observer.Logs.Model.Event
  alias Observer.Findings.{Cursor, Model.Finding, Presentation, Snapshot, Window}

  @sort_fields %{recent: :last_seen_at, occurrences: :occurrences, ratio: :ratio_ppm}

  @doc "按范围读取发现列表。"
  def list(scope, options) do
    with {:ok, identity} <- Window.identity(scope) do
      list_query(scoped(identity), identity, options)
    end
  end

  @doc "按 Gate 允许的范围和来源读取发现。"
  def visible_list(scope, source, actor, facts, options) do
    with {:ok, query} <- Gate.scope(Finding, scope, source, {actor, facts}),
         {:ok, identity} <- Window.identity(scope) do
      list_query(query, identity, Map.put(options, :source, source))
    end
  end

  defp list_query(base, identity, options) do
    with {:ok, limit} <- Snapshot.page_limit(options),
         {:ok, order} <- sort_order(options[:sort]),
         {:ok, query} <- filter(base, options),
         {:ok, boundaries} <- Periods.boundaries(options[:periods]),
         {:ok, query} <- time_filter(query, options),
         filters =
           Map.take(options, [
             :component,
             :detector,
             :include_inactive,
             :source,
             :status,
             :from,
             :until
           ]),
         binding = {identity, order, filters, boundaries},
         {:ok, after_cursor} <- Cursor.decode(binding, options[:cursor]) do
      rank = if boundaries, do: Periods.rank(:created_at, boundaries)
      query = exclude_future(query, boundaries)
      groups = if rank, do: Periods.counts(query, rank), else: []

      rows =
        query
        |> after_group_cursor(rank, order, after_cursor)
        |> rank_order(rank)
        |> ordered(order)
        |> limit(^(limit + 1))
        |> select([f], %{
          finding_id: f.finding_id,
          source: f.source,
          component: f.component,
          detector: f.detector,
          detector_version: f.detector_version,
          reason: f.reason,
          title: f.title,
          active: f.active,
          status: f.status,
          status_version: f.status_version,
          disposition_at: f.disposition_at,
          disposition_release: f.disposition_release,
          recurrence_at: f.recurrence_at,
          recurrence_release: f.recurrence_release,
          recurrence_from: f.recurrence_from,
          recurrence_until: f.recurrence_until,
          recurrence_ingested_before: f.recurrence_ingested_before,
          history_until: f.history_until,
          history_ingested_before: f.history_ingested_before,
          occurrences: f.occurrences,
          ratio_ppm: f.ratio_ppm,
          metrics: f.metrics,
          created_at: f.created_at,
          first_seen_at: f.first_seen_at,
          last_seen_at: f.last_seen_at,
          computed_at: f.computed_at,
          window_from: f.window_from,
          window_until: f.window_until,
          ingested_before: f.ingested_before
        })
        |> apply_groups(rank)
        |> Repo.all()

      entries = Enum.take(rows, limit)
      last = List.last(entries)

      with {:ok, cursor} <-
             Cursor.encode(
               binding,
               last && cursor_position(last, order)
             ) do
        {:ok,
         %{
           entries:
             Enum.map(entries, fn row ->
               row
               |> Presentation.describe()
               |> then(fn finding ->
                 if rank do
                   Map.put(finding, :period, Periods.name(row.group_rank))
                 else
                   finding
                 end
               end)
               |> Map.put(:snapshot_token, Cursor.snapshot_token(row))
               |> Map.drop([:history_until, :history_ingested_before])
             end),
           groups: groups,
           has_next_page: length(rows) > limit,
           end_cursor: cursor
         }}
      end
    end
  end

  @doc "在原已授权范围内查找公开发现 ID。"
  def detail(scope, id) do
    with {:ok, identity} <- Window.identity(scope), {:ok, id} <- uuid(id) do
      one(scoped(identity), id)
    end
  end

  @doc "从 Gate 限制过的查询中读取同一来源的发现。"
  def visible_detail(scope, source, actor, facts, id) do
    with {:ok, query} <- Gate.scope(Finding, scope, source, {actor, facts}),
         {:ok, id} <- uuid(id) do
      one(query, id)
    end
  end

  defp one(query, id) do
    case Repo.one(where(query, [f], f.finding_id == ^id)) do
      nil -> {:error, :finding_not_found}
      finding -> {:ok, finding}
    end
  end

  @doc "按公开 ID 一次读取同一已授权范围内的发现，保持请求顺序。"
  def details(scope, ids) when is_list(ids) and length(ids) <= 50 do
    with {:ok, identity} <- Window.identity(scope),
         {:ok, normalized} <- normalize_ids(ids) do
      case normalized do
        [] ->
          {:ok, []}

        ids ->
          found =
            scoped(identity)
            |> where([f], f.finding_id in ^ids)
            |> Repo.all()
            |> Map.new(&{&1.finding_id, &1})

          {:ok, ids |> Enum.map(&Map.get(found, &1)) |> Enum.reject(&is_nil/1)}
      end
    end
  end

  def details(_, _), do: {:error, :invalid_finding_filter}

  @doc "在处置事务中持锁读取平台 MCP 发现。"
  def locked_mcp(id) do
    with {:ok, identity} <- Window.identity(:global), {:ok, id} <- uuid(id) do
      query =
        from(f in scoped(identity),
          where: f.finding_id == ^id and f.source == "mcp",
          lock: "FOR UPDATE"
        )

      case Repo.one(query) do
        nil -> {:error, :finding_not_found}
        finding -> {:ok, finding}
      end
    end
  end

  @doc "锁定需要刷新发布复查快照的同范围 MCP 发现。"
  def locked_closed_mcp(window, detector) do
    from(f in scoped(window),
      where: f.detector == ^detector and f.source == "mcp" and f.status != "open",
      order_by: f.finding_id,
      lock: "FOR UPDATE"
    )
    |> Repo.all()
  end

  @doc "确定应继续检查的社区，包含尚需复核是否消退的发现。"
  def community_page(after_id, limit, %DateTime{} = now)
      when is_integer(after_id) and is_integer(limit) do
    threshold = DateTime.add(now, -30, :day)
    {:ok, global_identity} = Window.identity(:global)

    active =
      from(f in Finding,
        where:
          f.environment == ^global_identity.environment and f.active and
            f.community_id > ^after_id,
        select: f.community_id
      )

    events =
      from(e in Event,
        where:
          e.environment == ^global_identity.environment and e.community_id > ^after_id and
            e.occurred_at >= ^threshold,
        where: e.outcome == "unknown" or e.phase == "failed",
        select: e.community_id
      )

    ids = union(events, ^active)

    {:ok,
     Repo.all(
       from(id in subquery(ids),
         order_by: [asc: id.community_id],
         limit: ^limit,
         select: id.community_id
       )
     )}
  end

  defp uuid(id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> {:ok, id}
      :error -> {:error, :finding_not_found}
    end
  end

  defp normalize_ids(ids) do
    Enum.reduce_while(ids, {:ok, []}, fn id, {:ok, acc} ->
      case uuid(id) do
        {:ok, id} -> {:cont, {:ok, [id | acc]}}
        {:error, _reason} -> {:halt, {:error, :invalid_finding_filter}}
      end
    end)
    |> case do
      {:ok, ids} -> {:ok, ids |> Enum.reverse() |> Enum.uniq()}
      error -> error
    end
  end

  defp scoped(identity) do
    from(f in Finding,
      where: f.environment == ^identity.environment and f.scope_key == ^identity.scope_key
    )
  end

  defp filter(query, options) do
    active = Map.get(options, :include_inactive, false)
    source = options[:source]
    component = options[:component]
    detector = options[:detector]
    status = options[:status]

    if is_boolean(active) and dimension?(source) and dimension?(component) and
         dimension?(detector) and status in [nil, "open", "resolved", "ignored"] and
         is_nil(options[:login]) do
      query = visibility(query, active, status)
      query = if source, do: where(query, [f], f.source == ^source), else: query
      query = if component, do: where(query, [f], f.component == ^component), else: query
      query = if detector, do: where(query, [f], f.detector == ^detector), else: query
      {:ok, query}
    else
      {:error, :invalid_finding_filter}
    end
  end

  defp time_filter(query, options) do
    case {options[:from], options[:until]} do
      {nil, nil} ->
        {:ok, query}

      {%DateTime{} = start, nil} ->
        {:ok, where(query, [f], f.created_at >= ^start)}

      {nil, %DateTime{} = stop} ->
        {:ok, where(query, [f], f.created_at < ^stop)}

      {%DateTime{} = start, %DateTime{} = stop} ->
        if DateTime.before?(start, stop) do
          {:ok, where(query, [f], f.created_at >= ^start and f.created_at < ^stop)}
        else
          {:error, :invalid_finding_filter}
        end

      _ ->
        {:error, :invalid_finding_filter}
    end
  end

  defp exclude_future(query, nil), do: query

  defp exclude_future(query, {tomorrow, _, _, _, _}) do
    where(query, [f], is_nil(f.created_at) or f.created_at < ^tomorrow)
  end

  defp apply_groups(query, nil), do: query

  defp apply_groups(query, rank) do
    groups = %{group_rank: rank}
    select_merge(query, ^groups)
  end

  defp rank_order(query, nil), do: query

  defp rank_order(query, rank) do
    orders = [asc: rank]
    order_by(query, ^orders)
  end

  defp after_group_cursor(query, _, _, nil), do: query
  defp after_group_cursor(query, nil, order, cursor), do: after_cursor(query, order, cursor)

  defp after_group_cursor(query, rank, order, {group, value, time, id}) do
    within_group = position_condition(order, {value, time, id})
    where(query, ^dynamic([f], ^rank > ^group or (^rank == ^group and ^within_group)))
  end

  defp cursor_position(%{group_rank: group} = row, order) do
    {group, position(row, order), row.last_seen_at, row.finding_id}
  end

  defp cursor_position(row, order), do: {position(row, order), row.last_seen_at, row.finding_id}

  defp visibility(query, true, nil), do: query

  defp visibility(query, false, nil) do
    retained_after = DateTime.add(DateTime.utc_now(:second), -30, :day)

    where(
      query,
      [f],
      (f.active and f.status == "open") or
        (f.status != "open" and f.recurrence_at >= ^retained_after)
    )
  end

  defp visibility(query, false, "open"), do: where(query, [f], f.status == "open" and f.active)
  defp visibility(query, _, status), do: where(query, [f], f.status == ^status)

  defp dimension?(nil), do: true
  defp dimension?(value), do: is_binary(value) and byte_size(value) in 1..128

  defp sort_order(nil), do: {:ok, :last_seen_at}

  defp sort_order(sort) do
    case Map.fetch(@sort_fields, sort) do
      {:ok, field} -> {:ok, field}
      :error -> {:error, :invalid_finding_sort}
    end
  end

  defp ordered(query, :last_seen_at) do
    order_by(query, [f], desc: f.last_seen_at, desc: f.finding_id)
  end

  defp ordered(query, field) do
    order_by(query, [f], desc: field(f, ^field), desc: f.last_seen_at, desc: f.finding_id)
  end

  defp after_cursor(query, order, cursor), do: where(query, ^position_condition(order, cursor))

  defp position_condition(:last_seen_at, {_metric, time, id}) do
    dynamic([f], f.last_seen_at < ^time or (f.last_seen_at == ^time and f.finding_id < ^id))
  end

  defp position_condition(field, {metric, time, id}) do
    dynamic(
      [f],
      field(f, ^field) < ^metric or
        (field(f, ^field) == ^metric and
           (f.last_seen_at < ^time or (f.last_seen_at == ^time and f.finding_id < ^id)))
    )
  end

  defp position(_, :last_seen_at), do: 0
  defp position(finding, field), do: Map.fetch!(finding, field)
end
