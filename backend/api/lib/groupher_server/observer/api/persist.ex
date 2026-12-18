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

  @doc "在响应发送前更新同一行，保留最先记录的完成结果。"
  def complete(%{request_id: request_id} = attrs) do
    environment = Window.environment()

    request =
      from(r in Request,
        where: r.request_id == ^request_id and r.environment == ^environment and is_nil(r.status)
      )

    values = Map.take(attrs, [:community_id, :duration_ms, :status])
    Repo.update_all(request, [set: Map.to_list(values)], opts())
    {:ok, :pass}
  rescue
    _ -> failed(attrs, :api_request_not_recorded)
  end

  @doc "保存无需提前计量的已完成传输观测。"
  def record(attrs), do: insert(attrs, :api_request_not_recorded)

  defp insert(attrs, reason) do
    with {:ok, _} <-
           Repo.insert(struct!(Request, Map.put(attrs, :environment, Window.environment())), [
             {:on_conflict, :nothing},
             {:conflict_target, :request_id} | opts()
           ]) do
      {:ok, :pass}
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
    Logger.warning("API request observation could not be recorded",
      request_id: attrs[:request_id]
    )

    {:error, reason}
  end
end
