defmodule GroupherServerWeb.Schema.Account.Email do
  @moduledoc "本人邮箱验证与独立渠道选择。登录身份 -> DeliveryRoute -> 当前修订。"
  use Helper.GqlSchemaSuite
  alias GroupherServer.Messaging

  object :email_preferences do
    field(:verified, non_null(:boolean))
    field(:enabled, non_null(:boolean))
    field(:revision, non_null(:integer))
  end

  object :email_verification_request do
    field(:requested, non_null(:boolean))
  end

  object :account_email_queries do
    field :email_preferences, :email_preferences do
      middleware(M.Authorize, :login)
      resolve(fn _, _, %{context: %{cur_user: user}} -> Messaging.email_preferences(user.id) end)
    end
  end

  object :account_email_mutations do
    field :request_email_verification, :email_verification_request do
      middleware(M.Authorize, :login)

      resolve(fn _, _, %{context: %{cur_user: user}} ->
        Messaging.request_email_verification(user.id)
      end)
    end

    field :confirm_email_verification, :email_preferences do
      arg(:token, non_null(:string))
      middleware(M.Authorize, :login)

      resolve(fn _, args, %{context: %{cur_user: user}} ->
        Messaging.confirm_email_verification(user.id, args.token)
      end)
    end

    field :update_email_preferences, :email_preferences do
      arg(:enabled, non_null(:boolean))
      arg(:revision, non_null(:integer))
      middleware(M.Authorize, :login)

      resolve(fn _, args, %{context: %{cur_user: user}} ->
        Messaging.update_email_preferences(user.id, args.enabled, args.revision)
      end)
    end
  end
end
