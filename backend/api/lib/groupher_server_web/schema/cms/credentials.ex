defmodule GroupherServerWeb.Schema.CMS.Credentials do
  @moduledoc """
  Unified API/MCP credential management fields for authenticated browser sessions.

      Workspace -> credential management -> Credential + Grant
  """
  use Helper.GqlSchemaSuite
  alias GroupherServer.Auth
  alias GroupherServerWeb.GraphQL.PagiCost
  alias GroupherServerWeb.Resolvers.Credentials

  enum :credential_type do
    value(:manual)
    value(:oauth)
  end

  enum :credential_mode do
    value(:api)
    value(:mcp)
  end

  enum :credential_status do
    value(:active)
    value(:revoked)
    value(:expired)
  end

  input_object :credential_grant_input do
    field(:community, non_null(:string))
    field(:permissions, non_null(:json))
  end

  object :credential_action_option do
    field(:action, non_null(:string))
    field(:requires, non_null(list_of(non_null(:string))))
  end

  object :credential_grant do
    field(:id, non_null(:id))
    field(:community, non_null(:community))
    field(:permissions, non_null(:json))
    field(:can_update, non_null(:boolean))
    field(:can_revoke, non_null(:boolean))
  end

  object :credential do
    field(:id, non_null(:id))
    field(:user_id, non_null(:id))
    field(:is_owner, non_null(:boolean))
    field(:issuer, non_null(:user))
    field(:mode, non_null(:credential_mode))
    field(:name, non_null(:string))
    field(:type, non_null(:credential_type))
    field(:prefix, :string)
    field(:issued_at, non_null(:datetime))
    field(:expires_at, non_null(:datetime))
    field(:revoked_at, :datetime)
    field(:status, non_null(:credential_status))
    field(:last_used_at, :datetime)
    field(:grants, non_null(list_of(non_null(:credential_grant))))
    field(:can_revoke_credential, non_null(:boolean))
    field(:can_rotate, non_null(:boolean))
    field(:can_update, non_null(:boolean))
    field(:unmanaged_grant_count, non_null(:integer))
  end

  object :credential_page do
    field(:entries, non_null(list_of(non_null(:credential))))
    field(:total_count, non_null(:integer))
  end

  object :create_credential_payload do
    field(:credential, non_null(:credential))
    field(:token, non_null(:string))
  end

  object :credential_queries do
    field :credential_communities, non_null(list_of(non_null(:community))) do
      middleware(M.Authorize, :login)
      resolve(&Credentials.communities/3)
    end

    field :credential_grant_options, non_null(list_of(non_null(:credential_action_option))) do
      arg(:mode, non_null(:credential_mode))
      arg(:community, non_null(:string))
      middleware(M.Authorize, :login)
      resolve(&Credentials.options/3)
    end

    field :paged_credentials, non_null(:credential_page) do
      arg(:mode, :credential_mode)
      arg(:community, :string)
      arg(:status, :credential_status)
      arg(:pagi, :offset_pagi_input)
      complexity(PagiCost.for_offset(&Auth.credential_page_size/1))
      middleware(M.Authorize, :login)
      resolve(&Credentials.page/3)
    end
  end

  object :credential_mutations do
    field :create_credential, non_null(:create_credential_payload) do
      arg(:mode, non_null(:credential_mode))
      arg(:name, non_null(:string))
      arg(:expires_at, non_null(:datetime))
      arg(:grants, non_null(list_of(non_null(:credential_grant_input))))
      middleware(M.Authorize, :login)
      resolve(&Credentials.create/3)
    end

    field :add_credential_grant, non_null(:credential) do
      arg(:id, non_null(:id))
      arg(:community, non_null(:string))
      arg(:permissions, non_null(:json))
      middleware(M.Authorize, :login)
      resolve(&Credentials.add_grant/3)
    end

    field :update_credential_grant, non_null(:credential) do
      arg(:id, non_null(:id))
      arg(:community, non_null(:string))
      arg(:permissions, non_null(:json))
      middleware(M.Authorize, :login)
      resolve(&Credentials.update_grant/3)
    end

    field :rotate_credential, non_null(:create_credential_payload) do
      arg(:id, non_null(:id))
      middleware(M.Authorize, :login)
      resolve(&Credentials.rotate/3)
    end

    field :revoke_credential_grant, non_null(:credential) do
      arg(:id, non_null(:id))
      arg(:community, non_null(:string))
      middleware(M.Authorize, :login)
      resolve(&Credentials.revoke_grant/3)
    end

    field :revoke_credential, non_null(:credential) do
      arg(:id, non_null(:id))
      middleware(M.Authorize, :login)
      resolve(&Credentials.revoke/3)
    end
  end
end
