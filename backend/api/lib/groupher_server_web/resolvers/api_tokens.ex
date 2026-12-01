defmodule GroupherServerWeb.Resolvers.ApiTokens do
  @moduledoc """
  Resolves token management against the verified browser session and target community.

      Browser session -> community -> token management
  """
  alias GroupherServer.CMS

  def options(_root, args, %{context: %{browser_session_user: user}, schema: schema}) do
    CMS.api_token_grant_options(args.community, user, grant_options(schema))
  end

  def options(_root, _args, _info), do: {:error, CMS.permission_denied_error()}

  def page(_root, args, %{context: %{browser_session_user: user}}) do
    CMS.page_api_tokens(args.community, user, args)
  end

  def page(_root, _args, _info), do: {:error, CMS.permission_denied_error()}

  def create(_root, args, %{context: %{browser_session_user: user}, schema: schema}) do
    CMS.create_api_token(args.community, user, args, grant_options(schema))
  end

  def create(_root, _args, _info), do: {:error, CMS.permission_denied_error()}

  def revoke(_root, args, %{context: %{browser_session_user: user}}) do
    CMS.revoke_api_token(args.community, user, args.id)
  end

  def revoke(_root, _args, _info), do: {:error, CMS.permission_denied_error()}

  def grant_options(schema) do
    for root <- [:query, :mutation],
        {_key, field} <- Absinthe.Schema.lookup_type(schema, root).fields,
        [action: action] <- [Absinthe.Type.meta(field, :api)],
        {:ok, %{scope: :community, grantable: true}} <- [CMS.passport_catalog_action(action)] do
      action
    end
    |> Enum.uniq()
    |> Enum.sort()
  end
end
