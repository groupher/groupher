defmodule GroupherServer.Observer.Logs.Workflow do
  @moduledoc """
  已授权的诊断读取。列表、统计、详情和读取审计共用同一社区和筛选范围。

      Authorized query -> diagnostics query -> evidence and audit
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, Observer, Repo}
  alias Observer.Findings.{Cursor, Window}
  alias Observer.Periods
  alias Observer.Logs.{Query, Persist}
  alias Observer.Logs.Model.Input

  @doc "读取同一社区内已授权的诊断记录。"
  def read(community_id, actor_id, action, filter) when action in [:list, :stats, :detail] do
    with {:ok, normalized} <- normalize(filter),
         {:ok, normalized} <- validate_dimensions(normalized),
         {:ok, normalized} <- resolve_login(normalized),
         {:ok, periods} <- Periods.boundaries(filter[:periods]) do
      retained_after =
        DateTime.utc_now()
        |> DateTime.add(-Application.fetch_env!(:groupher_server, :logger_retention_days), :day)

      normalized = Map.put(normalized, :retained_after, retained_after)

      query =
        community_id
        |> Query.scoped(normalized)
        |> where(
          [e],
          e.occurred_at >= ^retained_after and e.occurred_at >= ^normalized.after and
            e.occurred_at < ^normalized.before
        )

      query = through_ingestion(query, normalized[:ingested_before])
      result = result(query, action, normalized, {community_id, periods})
      outcome = if match?({:ok, _}, result), do: "allowed", else: "invalid"
      Persist.audit(audit_community(community_id), actor_id, action, filter, outcome)
      result
    else
      {:error, reason} ->
        Persist.audit(audit_community(community_id), actor_id, action, filter, "invalid")
        {:error, reason}
    end
  end

  defp audit_community(:global), do: nil
  defp audit_community(id), do: id

  defp normalize(filter) do
    now = DateTime.utc_now(:second)
    tomorrow = DateTime.new!(Date.add(DateTime.to_date(now), 1), ~T[00:00:00])

    default_before =
      if is_map(filter[:periods]), do: filter.periods[:tomorrow] || tomorrow, else: tomorrow

    default_before = if match?(%DateTime{}, default_before), do: default_before, else: tomorrow
    after_time = filter[:after] || DateTime.add(default_before, -7, :day)
    before_time = filter[:before] || default_before

    if match?(%DateTime{}, after_time) and match?(%DateTime{}, before_time) and
         DateTime.compare(after_time, before_time) == :lt and
         DateTime.diff(before_time, after_time) <= 31 * 86_400 do
      {:ok,
       filter
       |> Map.delete(:initiator_key)
       |> Map.merge(%{after: after_time, before: before_time})}
    else
      {:error, :invalid_log_time_window}
    end
  end

  defp validate_dimensions(filter) do
    valid =
      (is_nil(filter[:job_id]) or (is_integer(filter[:job_id]) and filter[:job_id] > 0)) and
        (is_nil(filter[:component]) or
           filter[:component] in ["command", "ticket_projection"]) and
        (is_nil(filter[:level]) or filter[:level] in ["info", "warning", "error"]) and
        Enum.all?([:ticket_id, :operation_ref, :event_id], fn key ->
          is_nil(filter[key]) or match?({:ok, _}, Ecto.UUID.cast(filter[key]))
        end) and
        Enum.all?([:login, :http_request_id, :cursor], fn key ->
          is_nil(filter[key]) or
            (is_binary(filter[key]) and
               byte_size(filter[key]) <= if(key == :cursor, do: 2048, else: 512))
        end)

    if valid, do: {:ok, filter}, else: {:error, :invalid_log_filter}
  end

  defp resolve_login(%{login: login} = filter) when is_binary(login) do
    case Accounts.front_desk_user(login, mode: :internal, view: :default) do
      {:ok, user} -> {:ok, Map.put(filter, :initiator_key, Integer.to_string(user.id))}
      _ -> {:ok, Map.put(filter, :initiator_key, "unmatched")}
    end
  end

  defp resolve_login(filter), do: {:ok, filter}

  defp result(query, :list, filter, {scope, periods}) do
    binding =
      {:logs, Window.environment(), scope, periods, Map.drop(filter, [:cursor, :retained_after])}

    with {:ok, cursor} <- Cursor.decode(binding, filter[:cursor]) do
      groups =
        if periods, do: Periods.counts(query, Periods.rank(:occurred_at, periods)), else: []

      rows =
        query
        |> after_cursor(cursor)
        |> order_by([e], desc: e.occurred_at, desc: e.event_id)
        |> limit(51)
        |> Repo.all()

      {entries, rest} = Enum.split(rows, 50)
      last = List.last(entries)

      with {:ok, cursor} <- Cursor.encode(binding, last && {0, last.occurred_at, last.event_id}) do
        {:ok,
         %{
           groups: groups,
           retained_after: filter.retained_after,
           entries: entries,
           has_next_page: rest != [],
           end_cursor: cursor
         }}
      end
    end
  end

  defp result(query, :detail, filter, _) do
    case Repo.one(where(query, [e], e.event_id == ^filter.event_id)) do
      nil ->
        {:ok, nil}

      event ->
        inputs =
          from(i in Input,
            where: i.community_id == ^event.community_id and i.event_id == ^event.event_id
          )

        inputs = input_filter(inputs, :initiator_key, filter[:initiator_key])
        inputs = input_filter(inputs, :ticket_id, filter[:ticket_id])

        refs =
          Repo.all(
            from(i in inputs,
              where: not is_nil(i.operation_ref),
              distinct: true,
              select: i.operation_ref
            )
          )

        refs = if event.operation_ref, do: [event.operation_ref | refs], else: refs

        linked =
          from(i in Input,
            where:
              i.community_id == ^event.community_id and
                i.operation_ref in ^refs,
            select: i.event_id
          )

        related_query =
          Query.scoped(event.community_id, Map.take(filter, [:initiator_key, :ticket_id]))

        related_query =
          where(
            related_query,
            [e],
            e.occurred_at >= ^filter.retained_after and
              e.occurred_at >= ^filter.after and e.occurred_at < ^filter.before
          )

        related =
          related_query
          |> where(
            [e],
            e.event_id == ^event.event_id or e.operation_ref in ^refs or
              e.event_id in subquery(linked) or
              (not is_nil(e.job_id) and e.job_id == ^(event.job_id || -1))
          )
          |> through_ingestion(filter[:ingested_before])
          |> order_by([e],
            asc: e.occurred_at,
            asc_nulls_first: e.job_id,
            asc: e.attempt,
            asc: e.phase,
            asc: e.event_id
          )
          |> limit(100)
          |> Repo.all()

        inputs =
          Repo.all(
            from(i in inputs,
              select: %{
                change_id: i.change_id,
                ticket_id: i.ticket_id,
                operation_ref: i.operation_ref
              }
            )
          )

        {:ok, event |> Map.from_struct() |> Map.merge(%{related_events: related, inputs: inputs})}
    end
  end

  defp result(query, :stats, filter, _) do
    counts =
      Repo.all(
        from(e in query,
          group_by: [fragment("?::date", e.occurred_at), e.level],
          select: {fragment("?::date", e.occurred_at), e.level, count(e.event_id)}
        )
      )
      |> Map.new(fn {day, level, count} -> {{day, level}, count} end)

    buckets =
      for day <- Date.range(DateTime.to_date(filter.after), DateTime.to_date(filter.before)),
          Date.compare(day, DateTime.to_date(filter.before)) == :lt or
            Time.compare(DateTime.to_time(filter.before), ~T[00:00:00]) == :gt do
        %{
          day: day,
          info: Map.get(counts, {day, "info"}, 0),
          warning: Map.get(counts, {day, "warning"}, 0),
          error: Map.get(counts, {day, "error"}, 0)
        }
      end

    {:ok, %{retained_after: filter.retained_after, buckets: buckets}}
  end

  defp through_ingestion(query, nil), do: query

  defp through_ingestion(query, %DateTime{} = cutoff) do
    where(query, [event], event.inserted_at < ^cutoff)
  end

  defp input_filter(query, _field, nil), do: query
  defp input_filter(query, key, value), do: where(query, [i], field(i, ^key) == ^value)

  defp after_cursor(query, nil), do: query

  defp after_cursor(query, {0, time, id}) do
    where(query, [e], e.occurred_at < ^time or (e.occurred_at == ^time and e.event_id < ^id))
  end
end
