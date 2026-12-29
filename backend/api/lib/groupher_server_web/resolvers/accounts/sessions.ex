defmodule GroupherServerWeb.Resolvers.Accounts.Sessions do
  @moduledoc """
  Adapts session and identity GraphQL fields to Accounts authentication use cases.

      GraphQL session field -> this resolver -> Accounts session/auth facade
  """
  require GroupherServer.Accounts.Profiles.ErrorCat
  alias GroupherServer.Accounts
  alias Accounts.Profiles.ErrorCat

  @doc "Returns authentication errors, bootstraps a signed-in session, or reports an anonymous session as invalid."
  def session_state(_root, _args, %{context: %{auth_failure: code}}) do
    {:error, auth_failure_error(code)}
  end

  def session_state(_root, _args, %{context: %{service_auth_failure: code}}) do
    {:error, service_auth_failure_error(code)}
  end

  def session_state(_root, _args, %{context: %{cur_user: cur_user}}) do
    Accounts.session_state(cur_user)
  end

  def session_state(_root, _args, _info) do
    {:ok, %{is_valid: false}}
  end

  @doc "Projects the authorized communities of the verified MCP credential."
  def authorized_communities(_, _, %{
        context: %{
          public_operation: %{scope: :identity},
          actor: %GroupherServer.Auth.Actor{} = actor
        }
      }) do
    actions =
      GroupherServerWeb.Schema.PublicContract.grant_options(
        GroupherServerWeb.Schema,
        actor.credential.mode,
        actor.credential.type
      )

    GroupherServer.CMS.authorized_communities(actor, actions)
  end

  def authorized_communities(_, _, _), do: {:error, Accounts.account_login_error()}

  @doc "Adapts Auth-only acceptance redemption without disclosing failure details."
  def redeem_production_seed_login(_root, args, _info) do
    case GroupherServer.CMS.redeem_production_seed_login(
           args.credential,
           Map.get(args, :browser_session, %{})
         ) do
      {:ok, result} -> {:ok, result}
      {:error, _} -> {:error, "Acceptance credential unavailable"}
    end
  end

  @doc "Signs in with the provider identity and optional browser metadata, returning session credentials."
  def signin_oauth(_root, %{provider: provider} = args, _info) do
    Accounts.sign_in_with_oauth(
      provider,
      Map.get(args, :browser_session, %{}),
      args.flow_ref,
      Map.get(args, :return_to)
    )
  end

  @doc "Completes an OAuth registration using its verified flow."
  def complete_oauth_registration(_root, args, _info) do
    Accounts.complete_oauth_registration(
      args.flow_ref,
      args.login,
      Map.get(args, :browser_session, %{})
    )
  end

  @doc "Returns the summary of a pending registration flow to Auth."
  def oauth_registration_summary(_root, %{flow_ref: ref}, _info) do
    Accounts.oauth_registration_summary(ref)
  end

  @doc "Lists public OAuth providers and their admission states."
  def oauth_providers(_root, _args, _info) do
    {:ok, Accounts.list_oauth_providers()}
  end

  def oauth_link_start(_root, args, %{context: %{cur_user: user}}) do
    case Accounts.start_oauth_link(user, args) do
      {:ok, _} -> {:ok, %{done: true}}
      error -> error
    end
  end

  def oauth_link_claim(_root, args, %{context: %{cur_user: user}}) do
    Accounts.claim_oauth_link(user, args.ref, args.browser_session_ref, args.provider, args.nonce)
  end

  def oauth_link_verified(_root, args, %{context: %{cur_user: user}}) do
    Accounts.record_verified_oauth_identity(
      user,
      args.ref,
      args.browser_session_ref,
      args.identity
    )
  end

  def oauth_link_summary(_root, args, %{context: %{cur_user: user}}) do
    Accounts.oauth_link_summary(user, args.ref, args.browser_session_ref)
  end

  def oauth_link_cancel(_root, args, %{context: %{cur_user: user}}) do
    Accounts.cancel_oauth_link(user, args.ref, args.browser_session_ref)
  end

  def oauth_link_confirm(_root, args, %{context: %{cur_user: user}}) do
    Accounts.confirm_oauth_link(
      user,
      args.ref,
      args.browser_session_ref,
      args.provider,
      args.provider_id
    )
  end

  @doc "Refreshes the access token by session reference and translates session errors for GraphQL."
  def refresh_browser_session(_root, %{browser_session_ref: ref}, _info) do
    ref |> Accounts.refresh_browser_session() |> browser_session_result()
  end

  @doc "Revokes the session by reference and returns a done flag on success."
  def revoke_browser_session(_root, %{browser_session_ref: ref}, _info) do
    with {:ok, _result} <- Accounts.revoke_browser_session(ref) do
      {:ok, %{done: true}}
    end
  end

  @doc "Lists the account's sessions using the current session reference and requested pagination."
  def browser_sessions(_root, %{browser_session_ref: ref} = args, _info) do
    ref
    |> Accounts.page_browser_sessions_for_ref(Map.get(args, :pagi))
    |> browser_session_result()
  end

  @doc "Revokes another session by public reference in the account identified by the current session."
  def revoke_browser_session_public(
        _root,
        %{browser_session_ref: ref, public_ref: public_ref},
        _info
      ) do
    ref |> Accounts.revoke_browser_session_by_public_ref(public_ref) |> browser_session_result()
  end

  @doc "Revokes the account's other sessions, retaining the one identified by the supplied reference."
  def revoke_other_browser_sessions(_root, %{browser_session_ref: ref}, _info) do
    with {:ok, _result} <-
           ref
           |> Accounts.revoke_other_browser_sessions_for_ref()
           |> browser_session_result() do
      {:ok, %{done: true}}
    end
  end

  @doc "Lists OAuth bindings for the signed-in user's login."
  def linked_oauth_accounts(_root, _args, %{context: %{cur_user: cur_user}}) do
    Accounts.list_linked_oauth_accounts(cur_user.login)
  end

  @doc "Unlinks the binding identified by public reference from the signed-in account."
  def unlink_oauth_identity(_root, %{public_ref: public_ref}, %{context: %{cur_user: cur_user}}) do
    Accounts.unlink_oauth_identity(cur_user.login, public_ref)
  end

  defp browser_session_result({:error, reason}) do
    {:error, session_error(error_reason(reason))}
  end

  defp browser_session_result(result) do
    result
  end

  defp error_reason(ErrorCat.error_pattern(reason: reason)) do
    reason
  end

  defp error_reason(reason) when is_atom(reason) do
    reason
  end

  defp error_reason(_reason) do
    :unknown
  end

  defp auth_failure_error(code) do
    token_invalid = GroupherServer.Auth.contract_token_invalid()
    session_revoked = GroupherServer.Auth.contract_session_revoked()

    case code do
      ^token_invalid ->
        Accounts.invalid_browser_access_claims_error("Authorize: browser token is invalid")

      ^session_revoked ->
        Accounts.session_revoked_error("Browser Session revoked.")

      _ ->
        Accounts.invalid_browser_access_claims_error("Authorize: browser token is invalid")
    end
  end

  defp service_auth_failure_error(code) do
    if code == GroupherServer.Auth.contract_service_token_invalid() do
      GroupherServerWeb.ErrorCat.invalid_service_token(
        "Authorize: service identity could not be verified"
      )
    else
      GroupherServerWeb.ErrorCat.service_auth("Authorize: service identity could not be verified")
    end
  end

  defp session_error(:session_expired) do
    Accounts.session_expired_error("Browser Session expired.")
  end

  defp session_error(:session_revoked) do
    Accounts.session_revoked_error("Browser Session revoked.")
  end

  defp session_error(:session_not_found) do
    Accounts.session_revoked_error("Browser Session no longer exists.")
  end

  defp session_error(:current_session) do
    Accounts.current_session_error("The current Browser Session cannot be revoked here.")
  end

  defp session_error(:account_blocked) do
    Accounts.account_blocked_error("Account is blocked.")
  end

  defp session_error(_reason) do
    Accounts.session_unavailable_error("Browser Session operation failed.")
  end
end
