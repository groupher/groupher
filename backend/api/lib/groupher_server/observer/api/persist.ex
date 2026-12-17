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

  @doc "采集失败保留业务响应，按可信请求 ID 重放时保持首次记录。"
  def record(attrs) do
    opts = if Repo.in_transaction?(), do: [mode: :savepoint], else: []

    with {:ok, _} <-
           Repo.insert(struct!(Request, Map.put(attrs, :environment, Window.environment())), [
             {:on_conflict, :nothing},
             {:conflict_target, :request_id},
             {:log, false} | opts
           ]) do
      {:ok, :pass}
    else
      {:error, _} -> failed(attrs)
    end
  rescue
    _ -> failed(attrs)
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

  defp failed(attrs) do
    Logger.warning("API request observation could not be recorded",
      request_id: attrs[:request_id]
    )

    {:error, :api_request_not_recorded}
  end
end
