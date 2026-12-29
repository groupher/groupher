defmodule Mix.Tasks.Search.Rebuild do
  @moduledoc """
  停止 CMS 写入和后台任务后，执行 `mix search.rebuild --offline`。

      操作员确认停写 -> 单独启动 Repo -> 重建索引 -> 返回结果
  """

  use Mix.Task
  alias GroupherServer.{Repo, Search}

  @shortdoc "停机重建 PostgreSQL Artiments 索引"

  @impl Mix.Task
  def run(["--offline"]) do
    Mix.Task.run("app.config")

    case Ecto.Migrator.with_repo(Repo, fn _ -> Search.Rebuild.run() end) do
      {:ok, {:ok, result}, _} ->
        Mix.shell().info("rebuild_id=#{result.rebuild_id} active_count=#{result.active_count}")

      {:ok, {:error, reason}, _} ->
        Mix.raise("search.rebuild: #{inspect(reason)}")

      {:error, reason} ->
        Mix.raise("search.rebuild: #{inspect(reason)}")
    end
  end

  def run(_), do: Mix.raise("先停止 CMS 写入和后台任务，再执行 mix search.rebuild --offline")
end
