defmodule GroupherServerWeb.Middleware.AuthorizeApiField do
  @moduledoc """
  Restricts API credential requests to root fields explicitly exposed by the schema.

      Schema field metadata -> grant check -> resolver
  """
  @behaviour Absinthe.Middleware

  alias GroupherServer.{Auth, CMS}
  alias GroupherServerWeb.ErrorResponse
  alias GroupherServerWeb.Middleware.CredentialFieldAudit

  @impl true
  def call(%{context: %{public_operation: %{scope: :identity}}} = resolution, action) do
    CredentialFieldAudit.capture(resolution, action, nil)
  end

  def call(%{context: %{public_operation: operation}} = resolution, action) do
    authorize(resolution, operation, action)
  end

  def call(%{context: %{public_operations: operations}} = resolution, action) do
    case operations[resolution.definition.schema_node.identifier] do
      nil -> resolution |> CredentialFieldAudit.capture(nil, nil) |> denied("field_not_allowed")
      operation -> authorize(resolution, operation, action)
    end
  end

  def call(%{context: %{api_request: true}} = resolution, _) do
    resolution |> CredentialFieldAudit.capture(nil, nil) |> denied("field_not_allowed")
  end

  def call(resolution, _), do: resolution

  defp authorize(resolution, operation, action) do
    actor = resolution.context.actor
    community = get_in(resolution.arguments, operation.locator)
    grant = Auth.grant_for_community(actor, community)
    resolution = CredentialFieldAudit.capture(resolution, action, grant)

    cond do
      is_nil(grant) ->
        denied(resolution, "grant_missing")

      operation.scope == :community and resolution.context[:api_request] == true and
          grant.permissions[action] != true ->
        denied(resolution, "permission_denied")

      true ->
        with {:ok, scope} <- CMS.community_passport_scope(actor.user, grant.community),
             {:ok, true} <- GroupherServer.Passport.allowed?(actor, scope, action) do
          resolution
        else
          _ -> denied(resolution, "passport_denied")
        end
    end
  end

  defp denied(resolution, reason) do
    resolution
    |> CredentialFieldAudit.deny(reason)
    |> ErrorResponse.put_error(CMS.permission_denied_error())
  end
end
