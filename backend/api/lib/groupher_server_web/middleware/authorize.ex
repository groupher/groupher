# ---
# Absinthe.Middleware behaviour
# ---
defmodule GroupherServerWeb.Middleware.Authorize do
  @moduledoc """
  Rejects GraphQL fields that require a current authenticated user.

  It also projects credential-verification failures from the context into the
  shared GraphQL error contract.

  Business position:

      Absinthe context
        -> Authorize
        -> authenticated resolver or auth error
        -> GraphQL response
  """

  @behaviour Absinthe.Middleware

  alias GroupherServer.Accounts
  alias GroupherServerWeb.ErrorResponse

  @doc "Requires a current user and translates authentication failures into field errors."
  def call(%{context: %{cur_user: _}} = resolution, _info), do: resolution

  def call(%{context: %{auth_failure: code}} = resolution, _info) do
    error =
      if code == GroupherServer.Auth.contract_token_expired() do
        Accounts.session_expired_error("Authorize: browser token is expired")
      else
        Accounts.invalid_browser_access_claims_error("Authorize: browser token is invalid")
      end

    ErrorResponse.put_error(resolution, error)
  end

  def call(resolution, _) do
    ErrorResponse.put_error(resolution, Accounts.account_login_error())
  end
end
