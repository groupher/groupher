defmodule GroupherServer.EventHub.Publication do
  @moduledoc """
  事务所有者持有本次新事实的计数，成功提交后发出发布信号。

      事实事务 -> 新增计数 -> 提交后信号
  """

  alias GroupherServer.Repo

  @key {__MODULE__, :inserted}

  @doc "自管事务的发布入口。关闭采集时直接使用业务事务。"
  def transact(callback) when is_function(callback, 0) do
    cond do
      Repo.in_transaction?() -> {:error, :transaction_owner_required}
      Application.get_env(:groupher_server, :event_hub_signals, false) -> collect(callback)
      true -> Repo.transact_result(callback)
    end
  end

  def transact(_), do: {:error, :invalid_transaction}

  @doc false
  def inserted do
    case Process.get(@key) do
      nil -> nil
      count -> Process.put(@key, count + 1)
    end
  end

  defp collect(callback) do
    Process.put(@key, 0)
    result = Repo.transact_result(callback)
    count = Process.delete(@key)

    if match?({:ok, _}, result) and count > 0 do
      :telemetry.execute([:groupher_server, :event_hub, :publish], %{inserted: count}, %{})
    end

    result
  after
    Process.delete(@key)
  end
end
