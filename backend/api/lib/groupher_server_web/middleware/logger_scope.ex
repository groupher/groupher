defmodule GroupherServerWeb.Middleware.LoggerScope do
  @moduledoc """
  在根字段边界清理社区日志字段，避免同一 GraphQL 请求的兄弟字段串用社区。

      root field -> reset -> FrontDesk binds community -> resolver -> reset
  """
  @behaviour Absinthe.Middleware

  @impl true
  def call(%{context: %{actor: %{api_token: %{community_id: id}}}} = resolution, :begin) do
    Logger.metadata(community_id: id)
    resolution
  end

  def call(resolution, :begin), do: call(resolution, :reset)

  def call(resolution, :reset) do
    Logger.metadata(community_id: nil)
    resolution
  end
end
