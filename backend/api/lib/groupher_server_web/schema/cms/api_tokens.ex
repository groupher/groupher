defmodule GroupherServerWeb.Schema.CMS.ApiTokens do
  @moduledoc """
  Community token management fields for authenticated browser sessions.

      Dash -> GraphQL fields -> token management
  """
  use Helper.GqlSchemaSuite
  alias GroupherServerWeb.Resolvers.ApiTokens

  object :api_token do
    field(:id, non_null(:id))
    field(:user_id, non_null(:id))
    field(:name, non_null(:string))
    field(:prefix, non_null(:string))
    field(:permissions, non_null(:json))
    field(:expires_at, non_null(:datetime))
    field(:revoked_at, :datetime)
  end

  object :create_api_token_payload do
    field(:api_token, non_null(:api_token))
    field(:token, non_null(:string))
  end

  object :api_token_page do
    field(:entries, non_null(list_of(non_null(:api_token))))
    field(:total_count, non_null(:integer))
  end

  object :api_token_queries do
    field :api_token_grant_options, non_null(list_of(non_null(:string))) do
      arg(:community, non_null(:string))
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&ApiTokens.options/3)
    end

    field :paged_api_tokens, non_null(:api_token_page) do
      arg(:community, non_null(:string))
      arg(:pagi, :offset_pagi_input)
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&ApiTokens.page/3)
    end
  end

  object :api_token_mutations do
    field :create_api_token, non_null(:create_api_token_payload) do
      arg(:community, non_null(:string))
      arg(:name, non_null(:string))
      arg(:expires_at, non_null(:datetime))
      arg(:permissions, non_null(:json))
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&ApiTokens.create/3)
    end

    field :revoke_api_token, non_null(:api_token) do
      arg(:community, non_null(:string))
      arg(:id, non_null(:id))
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&ApiTokens.revoke/3)
    end
  end
end
