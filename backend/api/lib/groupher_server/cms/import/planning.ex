defmodule GroupherServer.CMS.Import.Planning do
  @moduledoc """
  从可信 Dataset、目标事实和用户决定构造不可变计划。只计算 JSON 值，不访问存储。

      已核验清单 -> 目标与映射校验 -> 导航及正文三方决策
      -> 引用校验与硬依赖 -> 执行单元及冲突
  """
  alias __MODULE__.{Comparison, Dependencies, Input, Navigation, Sharing}

  @doc "返回未完成目标的计划。存在冲突时调用方必须阻止确认。"
  def build(input) do
    with {:ok, facts} <- Input.validate(input),
         {:ok, nodes} <- Navigation.collect(facts),
         {:ok, sharing} <- Sharing.resolve(nodes, facts),
         facts = Map.put(facts, :sharing, sharing),
         {:ok, operations} <- Comparison.operations(nodes, facts),
         {:ok, result} <- Dependencies.group(operations, facts) do
      {:ok,
       %{
         "targets" => facts.targets,
         "units" => result.units,
         "operations" => result.operations,
         "conflicts" => result.conflicts,
         "decisions" => facts.decisions
       }}
    end
  end
end
