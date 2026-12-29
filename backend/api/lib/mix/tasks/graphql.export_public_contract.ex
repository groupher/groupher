defmodule Mix.Tasks.Graphql.ExportPublicContract do
  @moduledoc """
  公开 Schema -> SDL 与授权元数据 -> 写入或校验
  """
  @shortdoc "导出外部 SDL 与操作授权，--check 仅比较"
  use Mix.Task

  @dir Path.expand("../../../../../packages/contracts/operations", __DIR__)
  def run(args) when args in [[], ["--check"]] do
    Mix.Task.run("compile")
    {sdl, operations} = GroupherServerWeb.GraphQL.PublicSchema.render(GroupherServerWeb.Schema)

    for {name, content} <- [{"public.graphql", sdl}, {"operations.generated.json", operations}] do
      path = Path.join(@dir, name)

      if args == ["--check"] do
        unless current?(name, File.read(path), content), do: Mix.raise("过期的外部合同 #{name}")
      else
        File.mkdir_p!(@dir)
        File.write!(path, content)
      end
    end
  end

  def run(_), do: Mix.raise("mix graphql.export_public_contract [--check]")

  defp current?("operations.generated.json", {:ok, existing}, generated) do
    Jason.decode(existing) == {:ok, Jason.decode!(generated)}
  end

  defp current?(_, actual, expected), do: actual == {:ok, expected}
end
