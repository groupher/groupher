defmodule GroupherServer.CMS.Gate.Access do
  @moduledoc """
  Stable internal Facade. Infrastructure access belongs to the delegated Owner.

      caller -> GroupherServer.CMS.Gate.Access -> result
  """

  @doc "Admits a top-level Post comment on its request community binding."
  defdelegate post_comment(actor, article_id, community), to: GroupherServer.CMS.Gate.Access.Query

  @doc "Builds the public, writable binding query used to insert a ordinary Article upvote."
  defdelegate article_upvote_query(actor, target), to: GroupherServer.CMS.Gate.Access.Query

  @doc "Explains a ordinary Article upvote that inserted no row in the caller's transaction."
  defdelegate article_upvote_denial(actor, target), to: GroupherServer.CMS.Gate.Access.Query

  @doc "Authorizes a WorkingCopy-only save under shared Article admission in the Gate stage."
  defdelegate check_working_copy_save_in_transaction(actor, action, article, community),
    to: GroupherServer.CMS.Gate.Access.Query

  @doc "Authorizes the returned WorkingCopy in its caller-owned transaction."
  defdelegate check_working_copy_read_in_transaction(actor, article, community),
    to: GroupherServer.CMS.Gate.Access.Query

  @doc "Delegates access_check/3 to the owning implementation."
  defdelegate access_check(arg1, arg2, arg3), to: GroupherServer.CMS.Gate.Access.Query

  @doc "在只读快照中核对指定社区的草稿权限。"
  defdelegate draft_snapshot(actor, community, article), to: GroupherServer.CMS.Gate.Access.Check

  @doc "Checks Community admission against facts in a read-only snapshot."
  defdelegate community_snapshot_check(actor, action, community),
    to: GroupherServer.CMS.Gate.Access.Query

  @doc "Delegates check_in_transaction/3 to the owning implementation."
  defdelegate check_in_transaction(arg1, arg2, arg3), to: GroupherServer.CMS.Gate.Access.Query

  @doc "Delegates caller-owned Community workflow admission to the owning implementation."
  defdelegate check_community_workflow_in_transaction(actor, action, community),
    to: GroupherServer.CMS.Gate.Access.Query

  @doc "Delegates check_in_transaction/4 to the owning implementation."
  defdelegate check_in_transaction(arg1, arg2, arg3, arg4),
    to: GroupherServer.CMS.Gate.Access.Query

  @doc "Delegates the interaction-specific join-only check to the owning implementation."
  defdelegate check_interaction_in_transaction(actor, action, resource),
    to: GroupherServer.CMS.Gate.Access.Query

  @doc "Delegates the Comment-specific join-only check to the owning implementation."
  defdelegate check_comment_in_transaction(actor, action, comment),
    to: GroupherServer.CMS.Gate.Access.Query

  @doc "Delegates the request-Community Comment check without falling back to its origin."
  defdelegate check_comment_in_transaction(actor, action, comment, community),
    to: GroupherServer.CMS.Gate.Access.Query

  @doc "Delegates the Community Application join-only check to the owning implementation."
  defdelegate check_application_in_transaction(actor, action, application),
    to: GroupherServer.CMS.Gate.Access.Query

  @doc "Delegates Community creation admission inside the caller-owned transaction."
  defdelegate check_community_create_in_transaction(actor, target),
    to: GroupherServer.CMS.Gate.Access.Query

  @doc "Delegates with_application_check/4 to the owning implementation."
  defdelegate with_application_check(arg1, arg2, arg3, arg4),
    to: GroupherServer.CMS.Gate.Access.Query

  @doc "Delegates with_check/4 to the owning implementation."
  defdelegate with_check(arg1, arg2, arg3, arg4), to: GroupherServer.CMS.Gate.Access.Query

  @doc "Delegates with_community_check/4 to the owning implementation."
  defdelegate with_community_check(arg1, arg2, arg3, arg4),
    to: GroupherServer.CMS.Gate.Access.Query

  @doc "Delegates with_community_check/5 to the owning implementation."
  defdelegate with_community_check(arg1, arg2, arg3, arg4, arg5),
    to: GroupherServer.CMS.Gate.Access.Query
end
