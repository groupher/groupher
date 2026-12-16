defmodule GroupherServerWeb.GraphQL.Limits do
  @moduledoc "GraphQL 在线执行与离线回放共享的分入口预算。"

  @doc "返回普通入口单个文档的 Lexer Token 上限。"
  def token_limit(:ordinary), do: 2048

  @doc "返回指定入口的操作复杂度上限。"
  def max_complexity(:ordinary), do: :infinity
  def max_complexity(:api), do: 3000
  def max_complexity(:mcp), do: 3000
end
