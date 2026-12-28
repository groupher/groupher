defmodule GroupherServer.CMS.Gate.PassportAccess.Mcp do
  @moduledoc """
  MCP field admission is intentionally narrower than the community Passport catalog.

  Batch two exposes only the read-only analysis summary. New tools must extend this
  allowlist and their fixed operation documents together.

  MCP authorization -> Mcp.open_actions/0 -> Passport field admission -> resolver
  """

  alias GroupherServer.Auth.Actor
  alias GroupherServer.Passport
  alias GroupherServer.CMS.Gate.PassportAccess.Store

  @open_actions ["analysis.web.read"]

  @doc "Returns the Passport actions currently open to MCP authorizations."
  def open_actions, do: @open_actions

  @doc "Returns whether an action is currently open to MCP authorizations."
  def open?(action), do: action in @open_actions

  @doc "列出凭据 Grant 与当前用户权限交集非空的社区。"
  def authorized_communities(%Actor{grants: []}), do: {:ok, []}

  def authorized_communities(%Actor{user: user, grants: grants} = actor) do
    eligible =
      Enum.filter(grants, fn grant ->
        grant.community && Enum.any?(open_actions(), &(grant.permissions[&1] == true))
      end)

    if eligible == [] do
      {:ok, []}
    else
      with {:ok, scopes} <- Store.community_scopes(user, Enum.map(eligible, & &1.community_id)) do
        communities =
          for grant <- eligible,
              scope = scopes[grant.community_id],
              scope != nil,
              capabilities = allowed_actions(%{actor | grants: [grant]}, scope),
              capabilities != [] do
            %{
              slug: grant.community.slug,
              title: grant.community.title,
              capabilities: capabilities
            }
          end

        {:ok, Enum.sort_by(communities, & &1.slug)}
      end
    end
  end

  defp allowed_actions(actor, scope) do
    Enum.filter(open_actions(), &(Passport.allowed?(actor, scope, &1) == {:ok, true}))
  end
end
