defmodule GroupherServer.CMS.Logs.Workflow do
  @moduledoc """
  经过社区 Passport 授权的诊断读取入口，统计和分页共享筛选。

      GraphQL -> Workflow -> Passport / Query / 审计
  """
  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, Repo}
  alias CMS.Logs.{Query, Model.ReadAudit, Model.Input}

  @doc """
  执行一次列表、统计或详情读取并记录审计。

  ## Examples

      read(community, actor, :list, filter, scope)
  """
  def read(community, actor, action, filter, scope) do
    case authorize(community, actor, filter, scope) do
      {:ok, :pass} ->
        read_authorized(community, actor, action, filter)

      {:error, reason} ->
        audit(community, actor, action, filter, "denied")
        {:error, reason}
    end
  end

  defp read_authorized(community, actor, action, filter) do
    with {:ok, normalized} <- normalize(filter),
         {:ok, normalized} <- validate_dimensions(normalized),
         {:ok, normalized} <- resolve_login(normalized) do
      retained_after =
        DateTime.utc_now()
        |> DateTime.add(-Application.fetch_env!(:groupher_server, :logger_retention_days), :day)

      normalized = Map.put(normalized, :retained_after, retained_after)
      query = Query.scoped(community.id, normalized)
      query = where(query, [e], e.occurred_at >= ^retained_after)

      query =
        where(
          query,
          [e],
          e.occurred_at >= ^normalized.after and e.occurred_at < ^normalized.before
        )

      result = result(query, action, normalized)
      audit(community, actor, action, filter, "allowed")
      {:ok, result}
    else
      {:error, reason} ->
        audit(community, actor, action, filter, "invalid")
        {:error, reason}
    end
  end

  defp authorize(community, actor, filter, scope) do
    with %{actor_id: actor_id, community_id: community_id} <- scope,
         true <- actor_id == actor.id and community_id == community.id,
         {:ok, true} <- CMS.Passport.Store.allowed_community?(actor, scope, "logger.read"),
         {:ok, true} <- user_allowed(actor, scope, filter[:login]) do
      {:ok, :pass}
    else
      _ -> {:error, CMS.Passport.ErrorCat.permission_denied()}
    end
  end

  defp user_allowed(_actor, _scope, nil), do: {:ok, true}

  defp user_allowed(actor, scope, _login) do
    CMS.Passport.Store.allowed_community?(actor, scope, "logger.user.read")
  end

  defp normalize(filter) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    after_time = Map.get(filter, :after, DateTime.add(now, -7, :day))
    before_time = Map.get(filter, :before, now)

    if match?(%DateTime{}, after_time) and match?(%DateTime{}, before_time) and
         DateTime.compare(after_time, before_time) == :lt and
         DateTime.diff(before_time, after_time) <= 31 * 86_400 do
      {:ok, Map.merge(filter, %{after: after_time, before: before_time})}
    else
      {:error, CMS.ErrorCat.invalid_log_time_window()}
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
          is_nil(filter[key]) or (is_binary(filter[key]) and byte_size(filter[key]) <= 512)
        end)

    if valid, do: {:ok, filter}, else: {:error, CMS.ErrorCat.invalid_log_filter()}
  end

  defp resolve_login(%{login: login} = filter) when is_binary(login) do
    case Accounts.front_desk_user(login, mode: :internal, view: :default) do
      {:ok, user} -> {:ok, Map.put(filter, :initiator_key, Integer.to_string(user.id))}
      _ -> {:ok, Map.put(filter, :initiator_key, "unmatched")}
    end
  end

  defp resolve_login(filter), do: {:ok, filter}

  defp result(query, :list, filter) do
    query = after_cursor(query, filter[:cursor])

    rows =
      Repo.all(from(e in query, order_by: [desc: e.occurred_at, desc: e.event_id], limit: 51))

    entries = Enum.take(rows, 50)
    last = List.last(entries)

    %{
      retained_after: filter.retained_after,
      entries: entries,
      has_next_page: length(rows) > 50,
      end_cursor: if(last, do: encode_cursor(last), else: nil)
    }
  end

  defp result(query, :detail, filter) do
    case Repo.one(where(query, [e], e.event_id == ^filter.event_id)) do
      nil ->
        nil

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

        event |> Map.from_struct() |> Map.merge(%{related_events: related, inputs: inputs})
    end
  end

  defp result(query, :stats, filter) do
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

    %{retained_after: filter.retained_after, buckets: buckets}
  end

  defp input_filter(query, _field, nil), do: query
  defp input_filter(query, key, value), do: where(query, [i], field(i, ^key) == ^value)

  defp encode_cursor(event) do
    Base.url_encode64(DateTime.to_iso8601(event.occurred_at) <> "|" <> event.event_id,
      padding: false
    )
  end

  defp after_cursor(query, nil), do: query

  defp after_cursor(query, cursor) do
    with {:ok, raw} <- Base.url_decode64(cursor, padding: false),
         [time, id] <- String.split(raw, "|"),
         {:ok, time, _} <- DateTime.from_iso8601(time),
         {:ok, id} <- Ecto.UUID.cast(id) do
      where(query, [e], e.occurred_at < ^time or (e.occurred_at == ^time and e.event_id < ^id))
    else
      _ -> where(query, [e], false)
    end
  end

  defp audit(community, actor, action, filter, outcome) do
    options = if Repo.in_transaction?(), do: [mode: :savepoint], else: []

    Repo.insert(
      %ReadAudit{
        community_id: community.id,
        actor_id: actor.id,
        action: Atom.to_string(action),
        outcome: outcome,
        occurred_at: DateTime.utc_now() |> DateTime.truncate(:second),
        filter:
          filter
          |> Map.take([:login, :component, :level, :http_request_id])
          |> Map.new(fn {k, v} -> {to_string(k), v} end)
      },
      options
    )
  end
end
