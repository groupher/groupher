defmodule GroupherServer.CMS.Gate.PassportAccess.Mcp do
  @moduledoc """
  MCP field admission is intentionally narrower than the community Passport catalog.

  Batch two exposes only the read-only analysis summary. New tools must extend this
  allowlist and their fixed operation documents together.

  MCP authorization -> Mcp.open_actions/0 -> Passport field admission -> resolver
  """

  @open_actions ["analysis.web.read"]

  @doc "Returns the Passport actions currently open to MCP authorizations."
  def open_actions, do: @open_actions

  @doc "Returns whether an action is currently open to MCP authorizations."
  def open?(action), do: action in @open_actions
end
