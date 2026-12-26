defmodule Mix.Tasks.EventHub.List do
  use Mix.Task
  @moduledoc "Registry 校验 -> 路由筛选 -> 声明列表"
  @shortdoc "列出 EventHub 声明及执行责任"

  @impl true
  def run(args) do
    result = Mix.Tasks.EventHub.Check.registry!(args)
    Mix.shell().info(inspect(result, pretty: true, limit: :infinity))
  end
end
