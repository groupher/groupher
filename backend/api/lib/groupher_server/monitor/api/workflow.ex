defmodule GroupherServer.Monitor.API.Workflow do
  @moduledoc """
  先按来源和范围授权，再读取 API 记录及独立可见的关联。

      Actor / Passport -> 筛选授权 -> 版本一致的分页或真实记录详情
  """
  import Ecto.Query
  alias GroupherServer.{Accounts, Auth, CMS, Monitor, Repo}
  alias Auth.Actor
  alias Monitor.API.{Filter, Query, Snapshot}
  alias Monitor.Findings.Snapshot, as: PageSize
  alias Monitor.Gate

  @doc "复用列表的授权、筛选与可见范围，供指标和列表共同读取。"
  def selection(range, actor, facts, opts) do
    with {:ok, :pass} <- Gate.read_access(actor, range, "api", facts),
         {:ok, filters} <- Filter.normalize(opts),
         {:ok, :pass} <- Gate.logs_user_access(actor, range, facts, filters[:login]),
         {:ok, :pass} <- credential_access(actor, range, filters[:credential_id]),
         {:ok, user_id} <- user(filters[:login]),
         binding = {Monitor.Findings.Window.environment(), range, filters},
         {:ok, snapshot} <- open_page(binding, opts) do
      query =
        range
        |> Query.scoped(filters.record_type)
        |> Query.visible(filters.record_type, snapshot)
        |> Query.window(filters.record_type, filters)
        |> Filter.restrict(filters)
        |> Query.user(user_id)

      {:ok,
       %{query: query, filters: filters, snapshot: snapshot, binding: binding, user_id: user_id}}
    end
  end

  @doc "分页、完整计数及前后集合版本复核共享全部资格条件。"
  def page(range, actor, facts, opts) do
    with {:ok, %{query: query, filters: filters, snapshot: snapshot, binding: binding}} <-
           selection(range, actor, facts, opts),
         {:ok, first} <- PageSize.page_limit(opts) do
      version = Snapshot.version(query)

      with {:ok, :pass} <- Snapshot.unchanged(snapshot.version, version.version) do
        rows =
          query
          |> Query.after_position(filters.record_type, filters.sort, snapshot.position)
          |> Query.ordered(filters.record_type, filters.sort)
          |> limit(^(first + 1))
          |> Repo.all()

        {entries, rest} = Enum.split(rows, first)
        snapshot = %{snapshot | version: version.version}

        position =
          case List.last(entries) do
            nil -> nil
            last -> Query.position(last, filters.record_type, filters.sort)
          end

        with {:ok, :pass} <- Snapshot.unchanged(version.version, Snapshot.version(query).version),
             {:ok, token} <- Snapshot.encode(binding, snapshot),
             {:ok, cursor} <- Snapshot.encode(binding, snapshot, position) do
          {:ok,
           %{
             entries: Enum.map(entries, &Query.present/1),
             total: version.total,
             end_cursor: if(entries == [], do: nil, else: cursor),
             has_next_page: rest != [],
             snapshot_token: token,
             visible_until: snapshot.visible_until,
             retained_after: snapshot.retained_after,
             window_start: filters.after,
             window_end: filters.before
           }}
        end
      end
    end
  end

  @doc "直接定位记录后分别验证关联范围，不从一条决定授予完整请求的读取权。"
  def detail(range, actor, facts, %{record_type: type, record_id: id})
      when type in [:requests, :decisions] do
    with {:ok, :pass} <- Gate.read_access(actor, range, "api", facts),
         {:ok, snapshot} <- Snapshot.open(nil, nil),
         {:ok, query} <-
           range
           |> Query.scoped(type)
           |> Query.visible(type, snapshot)
           |> Query.identity(type, id),
         row when not is_nil(row) <- Repo.one(query) do
      record = Query.present(row)
      related = if type == :decisions, do: related_request(range, record.request_id, snapshot)

      with {:ok, decisions} <-
             related_decisions(range, actor, facts, type, related, record.request_id, snapshot) do
        {:ok,
         %{
           record: record,
           related_request: related && Query.present(related),
           related_decisions: decisions
         }}
      end
    else
      nil -> {:error, :api_record_not_found}
      {:error, _} = error -> error
    end
  end

  def detail(_, _, _, _), do: {:error, :api_record_not_found}

  defp open_page(binding, %{cursor: cursor, snapshot_token: token})
       when is_binary(cursor) and is_binary(token) do
    with {:ok, snapshot} <- Snapshot.open(binding, cursor),
         {:ok, expected} <- Snapshot.open(binding, token),
         true <-
           snapshot.version == expected.version and
             snapshot.visible_until == expected.visible_until do
      {:ok, snapshot}
    else
      _ -> {:error, :invalid_api_snapshot}
    end
  end

  defp open_page(binding, opts) do
    Snapshot.open(binding, opts[:cursor] || opts[:snapshot_token])
  end

  defp related_request(_, nil, _), do: nil

  defp related_request(range, id, snapshot) do
    {:ok, query} =
      range
      |> Query.scoped(:requests)
      |> Query.visible(:requests, snapshot)
      |> Query.identity(:requests, id)

    Repo.one(query)
  end

  defp related_decisions(_, _, _, :decisions, nil, _, _), do: {:ok, nil}
  defp related_decisions(_, _, _, _, _, nil, _), do: {:ok, nil}

  defp related_decisions(range, actor, facts, _, _, id, snapshot) do
    stop = DateTime.add(DateTime.truncate(snapshot.visible_until, :second), 1, :second)

    page(range, actor, facts, %{
      record_type: :decisions,
      request_id: id,
      after: DateTime.add(stop, -30, :day),
      before: stop
    })
  end

  defp user(nil), do: {:ok, nil}

  defp user(login) do
    case Accounts.front_desk_user(login, mode: :internal, view: :default) do
      {:ok, user} -> {:ok, user.id}
      _ -> {:ok, -1}
    end
  end

  defp credential_access(_, _, nil), do: {:ok, :pass}

  defp credential_access(%Actor{user: %{id: user_id} = user, credential: nil}, range, id) do
    with {:ok, credential} <- Accounts.get_credential(id),
         true <- credential.mode == :api,
         {:ok, communities} <- CMS.credential_communities(user) do
      lords = MapSet.new(communities, & &1.id)

      granted =
        Enum.any?(credential.grants, fn grant ->
          MapSet.member?(lords, grant.community_id) and
            (range == :global or range == {:community, grant.community_id})
        end)

      if credential.user_id == user_id or granted do
        {:ok, :pass}
      else
        {:error, :permission_denied}
      end
    else
      _ -> {:error, :permission_denied}
    end
  end

  defp credential_access(_, _, _), do: {:error, :permission_denied}
end
