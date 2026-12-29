defmodule Mix.Tasks.Subs.RetireTopics do
  @moduledoc """
  按当前 Search 永久下线声明核对指定社区旧条件。逐页提交，失败后使用输出的游标续查。

      mix subs.retire_topics COMMUNITY_REF 0

      社区与游标 -> 永久下线声明 -> 条件停用 -> 下一页游标
  """
  use Mix.Task
  alias GroupherServer.{EventHub, Repo, Subs}
  alias Subs.TopicRetirement

  @shortdoc "停用含永久下线字段的话题条件"

  @impl Mix.Task
  def run([ref, cursor]) do
    case Integer.parse(cursor) do
      {id, ""} when id >= 0 ->
        Mix.Task.run("app.config")

        case Ecto.Migrator.with_repo(Repo, fn _ ->
               EventHub.install_registry!()
               TopicRetirement.retire_page(ref, id)
             end) do
          {:ok, {:ok, page}, _} -> Mix.shell().info(inspect(page))
          _ -> Mix.raise("话题下线检查失败，原页未提交")
        end

      _ ->
        Mix.raise("游标须为非负整数")
    end
  end

  def run(_), do: Mix.raise("用法：mix subs.retire_topics COMMUNITY_REF CURSOR")
end
