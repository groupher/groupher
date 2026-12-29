defmodule GroupherServerWeb.Middleware.LoggerScope do
  @moduledoc """
  在根字段边界清理社区日志字段，避免同一 GraphQL 请求的兄弟字段串用社区。

      root field -> reset -> FrontDesk binds community -> resolver -> reset
  """
  @behaviour Absinthe.Middleware

  @impl true
  def call(resolution, :begin), do: resolution

  def call(resolution, :reset) do
    Logger.metadata(community_id: nil)
    resolution
  end
end
