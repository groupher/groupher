defmodule GroupherServer.EventHub.Publication do
  @moduledoc """
  事务所有者持有本次新事实的计数，成功提交后发出发布信号或尽力提示补扫。

      事实事务 -> 新增计数 -> 提交后信号与补扫提示
  """

  alias GroupherServer.{Jobs, Repo}
  alias GroupherServer.EventHub.Registry

  @key {__MODULE__, :inserted}
  @operation_key {__MODULE__, :operation}

  @doc "自管事务的发布入口；wake 仅在本次提交新增事实后提示补扫，不依赖观测开关。"
  def transact(callback, options \\ [])

  def transact(callback, options) when is_function(callback, 0) and is_list(options) do
    wake? = Keyword.get(options, :wake, false)

    cond do
      Repo.in_transaction?() or Process.get(@key) != nil ->
        {:error, :transaction_owner_required}

      wake? or Application.get_env(:groupher_server, :event_hub_signals, false) ->
        collect(fn -> Repo.transact_result(callback) end, wake?)

      true ->
        Repo.transact_result(callback)
    end
  end

  def transact(_, _), do: {:error, :invalid_transaction}

  @doc "保持 Ecto 事务返回合同；仅外层事务所有者在提交后提示，嵌套调用复用原计数。"
  def transaction(callback, options \\ []) when is_function(callback, 0) do
    wake? = Keyword.get(options, :wake, false)

    transaction_options = Keyword.delete(options, :wake)

    if Repo.in_transaction?() or Process.get(@key) != nil or not wake? do
      Repo.transaction(callback, transaction_options)
    else
      collect(fn -> Repo.transaction(callback, transaction_options) end, wake?)
    end
  end

  @doc false
  def inserted(operation_ref) do
    case Process.get(@key) do
      nil ->
        nil

      count ->
        if count == 0, do: Process.put(@operation_key, operation_ref)
        Process.put(@key, count + 1)
    end
  end

  defp collect(transaction, wake?) do
    Process.put(@key, 0)
    Process.put(@operation_key, nil)
    result = transaction.()
    count = Process.delete(@key)
    operation_ref = Process.delete(@operation_key)

    if match?({:ok, _}, result) and count > 0 do
      if Application.get_env(:groupher_server, :event_hub_signals, false) do
        :telemetry.execute([:groupher_server, :event_hub, :publish], %{inserted: count}, %{})
      end

      if wake? and not Jobs.config_skip_enqueue?() do
        Jobs.enqueue_best_effort(:event_hub_wake, nil, fn ->
          if map_size(Registry.current!().events) > 0 do
            Jobs.event_hub_wake(operation_ref)
          else
            {:ok, :skipped}
          end
        end)
      end
    end

    result
  after
    Process.delete(@key)
    Process.delete(@operation_key)
  end
end
