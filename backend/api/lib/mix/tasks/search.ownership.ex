defmodule Mix.Tasks.Search.Ownership do
  @moduledoc """
  停止源写入和后台任务后，通过已配置的写权身份执行单步切换。

      mix search.ownership status
      mix search.ownership freeze --offline OPERATION_UUID

  bind、freeze、take-over、pause、resume 每次只执行一项。切换后按输出的
  generation 更新部署配置。状态检查只返回阻断标记，不回显供应商身份。

      离线命令 -> 写权身份 -> 单步变更 -> 代次回执
  """

  use Mix.Task
  alias GroupherServer.{EventHub, Repo, Search}
  alias Search.IndexOwnership

  @shortdoc "检查或切换搜索写权"

  @impl Mix.Task
  def run(["status"]), do: with_repo(&IndexOwnership.drain_status/0)

  def run([action, "--offline", operation])
      when action in ~w(bind freeze take-over pause resume) do
    with_repo(fn ->
      target = Application.fetch_env!(:groupher_server, :search_writer_target)
      EventHub.install_registry!()

      with {:ok, state} <- transition(action, target, operation) do
        {:ok, Map.take(state, [:mode, :generation, :operation_ref])}
      end
    end)
  end

  def run(_), do: Mix.raise("用法：mix search.ownership status 或 ACTION --offline OPERATION_UUID")

  defp transition("bind", %{generation: 1} = target, operation) do
    IndexOwnership.bind(target, operation)
  end

  defp transition("freeze", target, operation) do
    IndexOwnership.freeze(target, target.generation, operation)
  end

  defp transition("take-over", target, operation) do
    IndexOwnership.take_over(target, target.generation, operation)
  end

  defp transition("pause", target, operation) do
    IndexOwnership.pause(target, target.generation, operation)
  end

  defp transition("resume", target, operation) do
    IndexOwnership.resume_projection(target, target.generation, operation)
  end

  defp transition(_, _, _), do: {:error, :invalid_search_action}

  defp with_repo(fun) do
    Mix.Task.run("app.config")

    case Ecto.Migrator.with_repo(Repo, fn _ -> fun.() end) do
      {:ok, {:ok, result}, _} -> Mix.shell().info(inspect(result))
      {:ok, {:error, reason}, _} -> Mix.raise("search.ownership: #{inspect(reason)}")
      {:error, reason} -> Mix.raise("search.ownership: #{inspect(reason)}")
    end
  end
end
