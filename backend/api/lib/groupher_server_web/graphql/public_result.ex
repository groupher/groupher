defmodule GroupherServerWeb.GraphQL.PublicResult do
  @moduledoc "命令 -> 回执 -> 响应扩展。将已确认的命令提交结果置于选集之外，保留 GraphQL 部分数据和错误。"
  use Absinthe.Phase

  def run(%{execution: %{context: %{public_operation: %{effect: :write}}}} = bp, _) do
    outcome = GroupherServer.CommandPipeline.Outcome.outcome() || :unknown
    result = Map.put(bp.result, :extensions, %{command: outcome})
    {:ok, %{bp | result: result}}
  end

  def run(bp, _), do: {:ok, bp}
end
