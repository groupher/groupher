defmodule GroupherServer.Observer.API.Persist do
  @moduledoc """
  独立记录 API transport 请求并分批清理到期数据。

      API 传输层 -> 请求幂等写入 -> 留存清理
  """

  require Logger
  import Ecto.Query

  alias GroupherServer.{Observer, Repo}
  alias Observer.Access.Model.Event
  alias Observer.API.Model.Request
  alias Observer.Findings.Window

  @doc "在操作准入前写入一行已认证用量。"
  def reserve(%{request_id: request_id} = attrs) when is_binary(request_id) do
    insert(attrs, :api_usage_not_recorded)
  end

  def reserve(attrs), do: failed(attrs, :api_usage_not_recorded)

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

    values = Map.take(attrs, [:community_id, :duration_ms, :status])

    case Repo.update_all(
           where(request, [r], is_nil(r.status)),
           [set: Map.to_list(values)],
           opts()
         ) do
      {1, _} -> {:ok, :pass}
      {0, _} -> completed_replay(attrs, environment)
    end
  rescue
    _ -> failed(attrs, :api_request_not_recorded)
  end

  def complete(attrs), do: failed(attrs, :api_request_not_recorded)

  @doc "保存无需提前计量的已完成传输观测。"
  def record(attrs), do: insert(attrs, :api_request_not_recorded)

  defp completed_replay(attrs, environment) do
    case Repo.one(from(r in Request, where: r.request_id == ^attrs.request_id), opts()) do
      nil ->
        failed(attrs, :api_request_reservation_missing)

      %{environment: ^environment, credential_id: credential_id, status: status}
      when credential_id == attrs.credential_id and not is_nil(status) ->
        {:ok, :pass}

      _ ->
        failed(attrs, :api_request_scope_mismatch)
    end
  end

  defp insert(attrs, reason) do
    environment = Window.environment()
    row = struct!(Request, Map.put(attrs, :environment, environment))

    with {:ok, _} <-
           Repo.insert(row, [on_conflict: :nothing, conflict_target: :request_id] ++ opts()) do
      identity =
        from(r in Request,
          where: r.request_id == ^attrs.request_id,
          select: %{
            environment: r.environment,
            credential_id: r.credential_id,
            community_ids: r.community_ids
          }
        )

      case Repo.one(identity, opts()) do
        %{environment: ^environment, credential_id: credential_id, community_ids: communities}
        when credential_id == row.credential_id and communities == row.community_ids ->
          {:ok, :pass}

        _ ->
          failed(attrs, reason)
      end
    else
      {:error, _} -> failed(attrs, reason)
    end
  rescue
    _ -> failed(attrs, reason)
  end

  @doc "对两类独立行集各执行一次有界清理。"
  def prune(cutoff, limit) do
    environment = Window.environment()

    requests =
      from(r in Request,
        where: r.environment == ^environment and r.occurred_at < ^cutoff,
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

  defp opts do
    if Repo.in_transaction?(), do: [log: false, mode: :savepoint], else: [log: false]
  end

  defp failed(attrs, reason) do
    :telemetry.execute([:groupher, :api, :collection, :failure], %{count: 1}, %{reason: reason})

    Logger.warning("API request observation could not be recorded",
      request_id: attrs[:request_id]
    )

    {:error, reason}
  end
end
