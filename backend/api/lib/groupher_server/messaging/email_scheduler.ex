defmodule GroupherServer.Messaging.EmailScheduler do
  @moduledoc """
  受控隔离调度器。每轮分页补扫、对账和领取。游标只用于公平扫描，
  原排期和未知尝试均在数据库中，重启从头扫描也不会重投已冻结项目。

      定时唤醒 -> 分页补扫 -> 未知尝试对账 -> 到期领取
  """
  use GenServer, restart: :transient

  alias GroupherServer.Messaging
  alias Messaging.{EmailAdapter, EmailWorker, DeliveryProvider}

  @doc "显式启用且持有持久账本时启动，默认关闭。"
  def start_link(_opts) do
    with {:ok, config} <- authorized() do
      GenServer.start_link(__MODULE__, config, name: __MODULE__)
    end
  end

  defp authorized do
    with {:ok,
          %{ledger: ledger, scheduler: %{enabled: true, interval_ms: interval, batch_size: size}} =
            config} <-
           EmailAdapter.current(),
         true <- interval in 1000..60000 and size in 1..100,
         {:ok, :persistent} <- DeliveryProvider.persistent(ledger) do
      {:ok,
       %{
         fingerprint: :crypto.hash(:sha256, :erlang.term_to_binary(config, [:deterministic])),
         interval_ms: interval,
         batch_size: size
       }}
    else
      _ -> {:error, :scheduler_disabled}
    end
  end

  @impl true
  def init(config) do
    state = %{config: config, dispatch: 0, reconcile: 0, recover: 0}
    schedule(state)
    {:ok, state}
  end

  @impl true
  def handle_info(:tick, state) do
    case authorized() do
      {:ok, config} when config == state.config ->
        size = config.batch_size

        next = %{
          state
          | reconcile: advance(EmailWorker.reconcile_page(state.reconcile, size)),
            recover: advance(EmailWorker.recover_due_page(state.recover, size)),
            dispatch: advance(EmailWorker.dispatch_page(state.dispatch, size))
        }

        schedule(next)
        {:noreply, next}

      _ ->
        {:stop, :normal, state}
    end
  end

  defp advance({:ok, []}), do: 0
  defp advance({:ok, rows}), do: rows |> List.last() |> elem(0)
  defp advance({:error, _}), do: 0

  defp schedule(state), do: Process.send_after(self(), :tick, state.config.interval_ms)
end
