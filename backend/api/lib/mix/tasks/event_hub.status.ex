defmodule Mix.Tasks.EventHub.Status do
  use Mix.Task
  @moduledoc "授权校验 -> 有界只读状态 -> 脱敏输出"
  @shortdoc "读取 EventHub 状态，不启动队列"

  alias GroupherServer.{EventHub, Repo}

  @impl true
  def run(args) do
    Mix.Task.run("compile")
    Mix.Task.run("loadpaths")
    Application.load(:groupher_server)

    filters =
      case OptionParser.parse!(args,
             strict: [listener: :string, failed: :boolean, limit: :integer]
           ) do
        {options, []} -> options
        _ -> Mix.raise("unexpected arguments")
      end

    case Ecto.Migrator.with_repo(Repo, fn _ -> EventHub.Query.status(:cli, filters) end) do
      {:ok, {:ok, report}, _} -> Mix.shell().info(inspect(report, pretty: true, limit: :infinity))
      {:ok, {:error, reason}, _} -> Mix.raise("EventHub: #{reason}")
      {:error, _} -> Mix.raise("EventHub repository unavailable")
    end
  end
end
