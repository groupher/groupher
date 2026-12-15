defmodule GroupherServerWeb.Schema.CMS.Press.Mutations do
  @moduledoc """
  Dashboard mutation boundary for CMS.Press configuration.

  Business position:

      Client
        -> Absinthe schema / Mutations
        -> resolver or domain context
        -> GraphQL response
  """

  use Helper.GqlSchemaSuite
  alias GroupherServer.Passport
  alias Passport.GateAction, as: Action

  object :cms_press_mutations do
    @desc "Updates a community's Press configuration."
    field :update_press_config, :press_config_payload do
      arg(:input, non_null(:update_press_config_input))
      arg(:command_id, non_null(:id))

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.dashboard_rss_update())
      resolve(&R.CMS.Press.update_press_config/3)
    end
  end
end
