defmodule GroupherServer.EventHub.Cutover do
  @moduledoc """
  停写并排空旧节点后，在启动 API 和消费者前检查持久工作归属。

      原传输待办 -> 来源路由 -> 普通工作和合并代次 -> 启动准入
  """

  import Ecto.Query

  alias GroupherServer.{CMS, EventHub, Repo}
  alias EventHub.{Model, Registry}

  @doc false
  def child_spec(registry), do: %{id: __MODULE__, start: {__MODULE__, :start_link, [registry]}}

  @doc false
  def start_link(registry) do
    if Application.get_env(:groupher_server, :env) == :prod do
      case check(registry) do
        {:ok, :ready} -> :ignore
        {:error, reason} -> {:error, reason}
      end
    else
      :ignore
    end
  end

  @doc "检查待交接、失败、领取中和延后工作，允许同路由重启继续处理。"
  def check(registry) do
    listeners = Map.keys(registry.listener_names)

    with {:ok, :ready} <- legacy_drained(registry.scopes),
         {:ok, :ready} <- sources_owned(registry),
         {:ok, :ready} <- work_owned(registry),
         false <-
           Repo.exists?(
             from(p in Model.Progress,
               where: p.requested > p.applied and p.listener_key not in ^listeners
             )
           ) do
      {:ok, :ready}
    else
      true -> {:error, :unowned_event_hub_work}
      {:error, _} = error -> error
    end
  end

  defp legacy_drained(scopes) do
    events =
      Enum.flat_map(scopes, fn
        :direct_mentions -> ["article.inbox_delivery", "comment.inbox_delivery"]
        :ticket_notice -> ["ticket.inbox_delivery"]
        _ -> []
      end)

    if events != [] and
         Repo.exists?(
           from(e in CMS.Outbox.Event,
             where: e.event in ^events and e.status != :done
           )
         ) do
      {:error, :legacy_notice_in_flight}
    else
      {:ok, :ready}
    end
  end

  defp sources_owned(registry) do
    query =
      from(e in Model.Event,
        where: e.dispatch_status != :dispatched,
        distinct: true,
        select: {e.type, e.payload_version, e.expected_routes},
        limit: ^(map_size(registry.events) + 1)
      )

    if Enum.all?(Repo.all(query), &owned?(registry, &1)) do
      {:ok, :ready}
    else
      {:error, :unowned_event_hub_source}
    end
  end

  defp owned?(registry, {type, version, routes}) do
    with {:ok, contract} <- Registry.event(registry, type, version),
         {:ok, ^routes} <- Registry.routes(registry, contract) do
      true
    else
      _ -> false
    end
  end

  # 监听键可跨多种业务来源复用。交接后仍须核对原事件版本和整份路由。
  defp work_owned(registry) do
    max_routes = Enum.sum_by(registry.events, fn {_, event} -> length(event.listeners) end)

    query =
      from(w in Model.WorkItem,
        join: e in Model.Event,
        on: e.id == w.event_id,
        where: w.status != :completed,
        distinct: true,
        select: {w.listener_key, e.type, e.payload_version, e.expected_routes},
        limit: ^(max_routes + 1)
      )

    if Enum.all?(Repo.all(query), fn {key, type, version, routes} ->
         match?(%{"listeners" => %{^key => _}}, routes) and
           owned?(registry, {type, version, routes})
       end) do
      {:ok, :ready}
    else
      {:error, :unowned_event_hub_work}
    end
  end
end
