defmodule Mix.Tasks.Graphql.CheckPagiComplexity do
  @shortdoc "检查已编译 Schema 的分页复杂度覆盖"
  @moduledoc """
  枚举编译后的 GraphQL 分页字段，缺少共享成本回调时打印字段并失败。

      compiled Schema -> PagiCoverage -> coverage count or failing fields
  """

  use Mix.Task

  alias GroupherServerWeb.GraphQL.PagiCoverage
  alias GroupherServerWeb.Schema

  @requirements ["compile"]

  @impl Mix.Task
  def run([]) do
    fields = PagiCoverage.fields(Schema)

    case {fields, PagiCoverage.missing(fields)} do
      {[], []} ->
        Mix.raise("编译后的 Schema 中没有 PagiInput 参数")

      {covered, []} ->
        Mix.shell().info("分页复杂度覆盖通过（#{length(covered)} 个字段）")

      {_fields, missing} ->
        Mix.raise("以下分页字段缺少统一复杂度回调：\n" <> Enum.join(missing, "\n"))
    end
  end

  def run(_args), do: Mix.raise("用法: mix graphql.check_pagi_complexity")
end
