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
  def call(%{context: %{api_request: true}} = resolution, nil) do
    resolution |> CredentialFieldAudit.capture(nil, nil) |> denied("field_not_allowed")
  end

  def call(%{context: %{api_request: true}} = resolution, action) when is_binary(action) do
    community = resolution.arguments[:community] || resolution.arguments[:community_ref]
    grant = Auth.grant_for_community(resolution.context[:actor], community)
    resolution = CredentialFieldAudit.capture(resolution, action, grant)

    case grant do
      nil -> denied(resolution, "grant_missing")
      %{permissions: %{^action => true}} -> resolution
      _grant -> denied(resolution, "permission_denied")
    end
  end

  def call(resolution, _), do: resolution

  defp denied(resolution, reason) do
    resolution
    |> CredentialFieldAudit.deny(reason)
    |> ErrorResponse.put_error(CMS.permission_denied_error())
  end
end
