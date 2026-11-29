defmodule GroupherServerWeb.Schema.CMS.Review.Mutations do
  @moduledoc """
  CMS resource decisions for current human review work.

  Business position:

      GraphQL human review mutation
        -> CMS review command field
          -> CMS review resolver
  """

  use Helper.GqlSchemaSuite
  import GroupherServerWeb.Schema.Helper.Fields, only: [enum_values: 1]
  alias GroupherServer.CMS
  require CMS

  enum(:review_action, do: enum_values(CMS.expand_review_result_action_values()))

  object :review_command_result do
    @desc "Identifier of the review command."
    field(:command_id, non_null(:id))
    @desc "Kind of reviewed content."
    field(:target_type, non_null(:artiment_review_target_type))
    @desc "ID of the reviewed target."
    field(:target_id, non_null(:string))
    @desc "Review action performed."
    field(:action, non_null(:review_action))
  end

  object :cms_review_mutations do
    @desc "Requests another review of an article in the given scope."
    field :recheck_article_v2, non_null(:review_command_result) do
      arg(:target, non_null(:artiment_review_target_input))
      arg(:scope, non_null(:review_bot_scope_input))
      arg(:command_id, non_null(:id))
      middleware(M.Authorize, :login)
      resolve(&R.CMS.Review.recheck_article/3)
    end

    @desc "Requests another review of a comment in the given scope."
    field :recheck_comment_v2, non_null(:review_command_result) do
      arg(:target, non_null(:artiment_review_target_input))
      arg(:scope, non_null(:review_bot_scope_input))
      arg(:command_id, non_null(:id))
      middleware(M.Authorize, :login)
      resolve(&R.CMS.Review.recheck_comment/3)
    end

    @desc "Approves the current review of an article."
    field :approve_article_v2, non_null(:review_command_result) do
      arg(:target, non_null(:artiment_review_target_input))
      arg(:command_id, non_null(:id))
      middleware(M.Authorize, :login)
      resolve(&R.CMS.Review.decide_content/3)
    end

    @desc "Rejects the current review of an article."
    field :reject_article_v2, non_null(:review_command_result) do
      arg(:target, non_null(:artiment_review_target_input))
      arg(:command_id, non_null(:id))
      middleware(M.Authorize, :login)
      resolve(&R.CMS.Review.decide_content/3)
    end

    @desc "Approves the current review of a comment."
    field :approve_comment_v2, non_null(:review_command_result) do
      arg(:target, non_null(:artiment_review_target_input))
      arg(:command_id, non_null(:id))
      middleware(M.Authorize, :login)
      resolve(&R.CMS.Review.decide_content/3)
    end

    @desc "Rejects the current review of a comment."
    field :reject_comment_v2, non_null(:review_command_result) do
      arg(:target, non_null(:artiment_review_target_input))
      arg(:command_id, non_null(:id))
      middleware(M.Authorize, :login)
      resolve(&R.CMS.Review.decide_content/3)
    end
  end
end
