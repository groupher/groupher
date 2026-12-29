defmodule GroupherServer.AlertWall.Authorization do
  @moduledoc """
  Checks community review permissions. Explicit Passport callbacks let tests verify error propagation.

      AlertWall query or command -> community Passport scope -> permission result
  """

  alias GroupherServer.CMS

  @doc "Checks a community permission using Passport."
  def check_community(actor, community, permission) do
    check_community(
      actor,
      community,
      permission,
      &CMS.community_passport_scope/2,
      &GroupherServer.Passport.allowed?/3
    )
  end

  @doc "Checks a community permission with explicit Passport callbacks."
  def check_community(actor, community, permission, load_scope, allowed?) do
    case load_scope.(actor, community) do
      {:error, :invalid_scope} ->
        {:error, CMS.permission_denied_error()}

      {:error, _} = error ->
        error

      {:ok, scope} ->
        case allowed?.(actor, scope, permission) do
          {:ok, true} -> {:ok, :pass}
          {:ok, false} -> {:error, CMS.permission_denied_error()}
          {:error, _} = error -> error
          _ -> {:error, CMS.permission_denied_error()}
        end

      _ ->
        {:error, CMS.permission_denied_error()}
    end
  end
end
