defmodule GroupherServer.CommandPipeline.Outcome do
  @moduledoc """
  命令 -> 提交 -> 回执

  仅在请求进程显式启用时记录命令事务的确认结果。
  在事务返回后记录，早于业务呈现与 GraphQL 字段解析。
  """
  def observe(fun) do
    previous = Process.put(__MODULE__, :rejected)

    try do
      fun.()
    after
      if previous, do: Process.put(__MODULE__, previous), else: Process.delete(__MODULE__)
    end
  end

  def record(outcome) do
    if Process.get(__MODULE__), do: Process.put(__MODULE__, outcome)
    {:ok, outcome}
  end

  def outcome, do: Process.get(__MODULE__)
end
