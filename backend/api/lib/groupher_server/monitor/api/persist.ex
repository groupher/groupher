defmodule GroupherServer.Monitor.API.Persist do
  @moduledoc """
  独立记录 API transport 请求并分批清理到期数据。

      API 传输层 -> 请求幂等写入 -> 留存清理
  """

  require Logger
  import Ecto.Query

  alias GroupherServer.{Monitor, Repo}
  alias Monitor.Access.Model.Event
  alias Monitor.API.Model.Request
  alias Monitor.Findings.Window

  @completion_fields ~w(community_id duration_ms status execution_status execution_error_count execution_error_classes operation_type root_field_count access_complete)a

  @doc "操作准入前只预留计量身份，不接受任何完成结果。"
  def reserve(
        %{request_id: request_id, credential_id: credential_id, community_ids: communities} =
          attrs
      )
      when is_binary(request_id) and byte_size(request_id) <= 128 and is_integer(credential_id) and
             credential_id > 0 and is_list(communities) do
    attrs =
      attrs
      |> Map.take([:request_id, :credential_id, :community_ids, :occurred_at])
      |> Map.put(:community_ids, Enum.sort(Enum.uniq(communities)))

    insert(attrs, :api_usage_not_recorded)
  end

  def reserve(attrs), do: failed(attrs, :api_usage_not_recorded)

  @doc "执行前将全部目标已确认的单社区事实绑定到同一预留；失败不阻断业务。"
  def target(%{request_id: id, credential_id: credential, community_id: community} = attrs)
      when is_binary(id) and is_integer(credential) and is_integer(community) and community > 0 do
    query =
      from(r in Request,
        where:
          r.request_id == ^id and r.environment == ^Window.environment() and
            r.credential_id == ^credential and is_nil(r.status) and
            (is_nil(r.community_id) or r.community_id == ^community)
      )

    case repo().update_all(query, [set: [community_id: community]], opts()) do
      {1, _} ->
        Monitor.Collection.event(:api, :activity, attrs)
        {:ok, :bound}

      {0, _} ->
        failed(attrs, :api_request_target_not_recorded)
    end
  rescue
    _ -> failed(attrs, :api_request_target_not_recorded)
  end

  def target(_), do: {:ok, :unattributed}

  @doc "仅补齐同环境、同凭据的预留；重放保留首次结果，缺失或身份冲突独立报告。"
  def complete(
        %{
          request_id: request_id,
          credential_id: credential_id,
          status: status,
          duration_ms: duration
        } = attrs
      )
      when is_binary(request_id) and is_integer(credential_id) and status in 100..599 and
             is_integer(duration) and duration >= 0 and duration <= 2_147_483_647 do
    environment = Window.environment()

    request =
      from(r in Request,
        where:
          r.request_id == ^request_id and r.environment == ^environment and
            r.credential_id == ^credential_id
      )

    query =
      if is_integer(attrs[:community_id]) do
        where(request, [r], is_nil(r.community_id) or r.community_id == ^attrs.community_id)
      else
        request
      end

    values = Map.take(attrs, @completion_fields)
    values = if is_nil(attrs[:community_id]), do: Map.delete(values, :community_id), else: values
    values = Map.put(values, :completed_at, DateTime.utc_now(:second))

    case repo().update_all(
           where(query, [r], is_nil(r.status) and is_nil(r.completed_at)),
           [set: Map.to_list(values)],
           opts()
         ) do
      {1, _} ->
        Monitor.Collection.event(:api, :success, attrs)
        {:ok, :pass}

      {0, _} ->
        completed_replay(attrs, environment)
    end
  rescue
    _ -> failed(attrs, :api_request_not_recorded)
  end

  def complete(attrs), do: failed(attrs, :api_request_not_recorded)

  @doc "保存无需提前计量的已完成传输观测。"
  def record(%{request_id: id, status: status, duration_ms: duration} = attrs)
      when is_binary(id) and byte_size(id) <= 128 and status in 100..599 and is_integer(duration) and
             duration >= 0 and duration <= 2_147_483_647 do
    if is_nil(attrs[:credential_id]) do
      attrs
      |> Map.put(:completed_at, DateTime.utc_now(:second))
      |> insert(:api_request_not_recorded)
    else
      failed(attrs, :api_request_scope_mismatch)
    end
  end

  def record(attrs), do: failed(attrs, :api_request_not_recorded)

  defp completed_replay(attrs, environment) do
    case repo().one(from(r in Request, where: r.request_id == ^attrs.request_id), opts()) do
      nil ->
        failed(attrs, :api_request_reservation_missing)

      %{
        environment: ^environment,
        credential_id: credential_id,
        status: status,
        community_id: community
      }
      when credential_id == attrs.credential_id and not is_nil(status) ->
        if is_nil(attrs[:community_id]) or attrs.community_id == community do
          {:ok, :pass}
        else
          failed(attrs, :api_request_scope_mismatch)
        end

      _ ->
        failed(attrs, :api_request_scope_mismatch)
    end
  end

  defp insert(attrs, reason) do
    environment = Window.environment()
    row = struct!(Request, Map.put(attrs, :environment, environment))

    entry =
      row |> Map.from_struct() |> Map.delete(:__meta__) |> Map.put(:id, Ecto.UUID.generate())

    {inserted, _} =
      repo().insert_all(
        Request,
        [entry],
        [on_conflict: :nothing, conflict_target: :request_id] ++ opts()
      )

    identity =
      from(r in Request,
        where: r.request_id == ^attrs.request_id,
        select: %{
          environment: r.environment,
          credential_id: r.credential_id,
          community_ids: r.community_ids
        }
      )

    case repo().one(identity, opts()) do
      %{environment: ^environment, credential_id: credential_id, community_ids: communities}
      when credential_id == row.credential_id ->
        if canonical(communities) == canonical(row.community_ids) do
          if inserted == 1 do
            result = if is_nil(row.completed_at), do: :activity, else: :success
            Monitor.Collection.event(:api, result, attrs)
          end

          {:ok, :pass}
        else
          failed(attrs, reason)
        end

      _ ->
        failed(attrs, reason)
    end
  rescue
    _ -> failed(attrs, reason)
  end

  defp canonical(nil), do: nil
  defp canonical(ids), do: ids |> Enum.uniq() |> Enum.sort()

  @doc "对两类独立行集各执行一次有界清理。"
  def prune(cutoff, limit) do
    environment = Window.environment()

    month_start =
      DateTime.utc_now(:second)
      |> DateTime.to_date()
      |> Date.beginning_of_month()
      |> DateTime.new!(~T[00:00:00], "Etc/UTC")

    requests =
      from(r in Request,
        where: r.environment == ^environment and r.occurred_at < ^cutoff,
        where: is_nil(r.credential_id) or (r.occurred_at < ^month_start and not is_nil(r.status)),
        order_by: [r.occurred_at, r.id]
      )

    decisions =
      from(e in Event,
        where: e.environment == ^environment and e.mode == :api and e.inserted_at < ^cutoff,
        order_by: [e.inserted_at, e.id]
      )

    {:ok, %{more?: remove(Request, requests, limit) + remove(Event, decisions, limit) >= limit}}
  end

  defp remove(schema, query, limit) do
    ids = from(r in query, limit: ^limit, select: r.id)
    {count, _} = Repo.delete_all(from(r in schema, where: r.id in subquery(ids)))
    count
  end

  defp repo, do: Application.get_env(:groupher_server, :api_request_repo, Repo)

  defp opts do
    if Repo.in_transaction?(), do: [log: false, mode: :savepoint], else: [log: false]
  end

  defp failed(attrs, reason) do
    Monitor.Collection.event(:api, :failure, Map.put(attrs, :reason, reason))

    Logger.warning("API request observation could not be recorded",
      request_id: attrs[:request_id]
    )

    {:error, reason}
  end
end
