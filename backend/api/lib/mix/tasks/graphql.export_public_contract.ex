defmodule Mix.Tasks.Graphql.ExportPublicContract do
  @moduledoc """
  公开 Schema -> SDL 与授权元数据 -> 写入或校验
  """
  @shortdoc "导出外部 SDL 与操作授权，--check 仅比较"
  use Mix.Task

  @dir Path.expand("../../../../../packages/contracts/operations", __DIR__)
  @monitor Path.expand("../../../priv/monitor_operations.generated.json", __DIR__)

  def run(args) when args in [[], ["--check"]] do
    Mix.Task.run("compile")
    {sdl, operations} = GroupherServerWeb.GraphQL.PublicSchema.render(GroupherServerWeb.Schema)

    monitor =
      operations
      |> Jason.decode!(objects: :ordered_objects)
      |> Enum.map(fn {name, entry} -> {name, entry["observation"] || %{}} end)
      |> Jason.OrderedObject.new()
      |> Jason.encode!(pretty: true)

    outputs = [
      {Path.join(@dir, "public.graphql"), sdl},
      {Path.join(@dir, "operations.generated.json"), operations},
      {@monitor, monitor}
    ]

    for {path, content} <- outputs do
      name = Path.basename(path)

      if args == ["--check"] do
        unless current?(name, File.read(path), content) do
          Mix.raise("过期的外部合同 #{path}", exit_status: 10)
        end
      else
        File.mkdir_p!(Path.dirname(path))
        if File.read(path) != {:ok, content}, do: File.write!(path, content)
      end
    end
  end

  def run(_), do: Mix.raise("mix graphql.export_public_contract [--check]")

  defp current?(name, {:ok, existing}, generated)
       when name in ["operations.generated.json", "monitor_operations.generated.json"] do
    Jason.decode(existing) == {:ok, Jason.decode!(generated)}
  end

  defp current?(_, actual, expected), do: actual == {:ok, expected}
end
