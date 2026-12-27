defmodule Mix.Tasks.EventHub.Check do
  use Mix.Task
  @moduledoc "应用模块清单 -> Registry 校验 -> 声明统计"
  @shortdoc "校验当前构建的 EventHub 声明"
  alias GroupherServer.EventHub

  @impl true
  def run(args) do
    registry = registry!(args)

    Mix.shell().info(
      "EventHub #{registry.identity.instance} #{registry.identity.build}: #{length(registry.events)} events, #{length(registry.listeners)} listeners"
    )

    for cycle <- registry.cycles, do: Mix.shell().error("Cycle: #{inspect(cycle)}")
  end

  @doc false
  def registry!(args) do
    Mix.Task.run("compile")
    Mix.Task.run("loadpaths")
    Application.load(:groupher_server)
    EventHub.check_declarations!()
    EventHub.install_registry!()

    filters =
      OptionParser.parse!(args,
        strict: [event: :string, listener: :string, instance: :string, build: :string]
      )

    case filters do
      {options, []} ->
        case EventHub.describe(EventHub.registry!(), options) do
          {:ok, result} -> result
          {:error, reason} -> Mix.raise("EventHub: #{reason}")
        end

      _ ->
        Mix.raise("Unexpected arguments")
    end
  end
end
