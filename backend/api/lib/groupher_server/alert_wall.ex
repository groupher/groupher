defmodule GroupherServer.AlertWall do
  @moduledoc """
  Public boundary for scoped risk items, user reports and Wall actions.

      CMS / Accounts command -> AlertWall interface -> alert_wall facts
  """

  alias GroupherServer.AlertWall
  alias AlertWall.{Persist, Query}

  @doc "Returns the default size when the entire pagination input is omitted."
  defdelegate default_page_size(), to: Query

  @doc "Returns the missing AlertWall item error."
  defdelegate item_not_found_error(), to: GroupherServer.AlertWall.ErrorCat, as: :item_not_found

  @doc "Returns the invalid AlertWall report error."
  defdelegate invalid_report_error(), to: GroupherServer.AlertWall.ErrorCat, as: :invalid_report

  @doc "Pages items visible to a scoped reviewer."
  defdelegate page_items(scope, filter, actor, pagi \\ nil), to: Query, as: :list_items

  @doc "Loads one reviewer-visible item."
  defdelegate item(item_id, actor), to: Query, as: :item

  @doc "Lists reports for a reviewer-visible Wall item."
  defdelegate page_item_reports(item_id, actor, pagi \\ nil), to: Query, as: :item_reports

  @doc "Lists the current user's report history."
  defdelegate page_own_reports(actor, filter, pagi \\ nil), to: Query, as: :my_reports

  @doc "Counts active reports authored by an account."
  defdelegate count_active_reports_by_user(user_id), to: Query, as: :reported_count

  @doc "Runs an authorized, Receipt-backed resolution of one Wall item."
  defdelegate resolve_item(item_id, resolution, expected_version, actor, command_id),
    to: GroupherServer.AlertWall.Commands.Resolve,
    as: :execute

  @doc "Runs a CMS target report through the shared CommandPipeline Receipt."
  defdelegate submit_report(target, report_type, details, actor, command_id),
    to: GroupherServer.AlertWall.Commands.SubmitReport,
    as: :execute

  @doc "Evaluates the review threshold for a committed report."
  defdelegate evaluate_report_threshold(report_id), to: AlertWall.ReportReview, as: :evaluate

  @doc "Withdraws one report owned by the current account through a Receipt-backed command."
  defdelegate withdraw_report(report_id, actor, command_id),
    to: GroupherServer.AlertWall.Commands.WithdrawReport,
    as: :execute

  @doc "Adds or updates an item from a trusted owner inside its transaction."
  defdelegate add_in_transaction(attrs, operation_ref), to: Persist

  @doc "Resolves an item while retaining its full history."
  defdelegate resolve_in_transaction(item_id, resolution, operation_ref, actor), to: Persist

  @doc "Supersedes an item whose subject is no longer current."
  defdelegate supersede_in_transaction(item_id, operation_ref, source), to: Persist

  @doc "Creates one report attached to the item for the reported content."
  defdelegate submit_report_in_transaction(attrs, operation_ref), to: Persist

  @doc "Withdraws one reporter-owned report and returns all items whose projection may change."
  defdelegate withdraw_report_in_transaction(report_id, reporter_id), to: Persist

  @doc "Counts unresolved reports that still apply to an item."
  defdelegate count_active_item_reports(item_id), to: Persist, as: :active_report_count

  @doc "Counts distinct active reporters for one item and observed content version."
  defdelegate active_reporter_count(item_id, observed_version), to: Persist

  @doc "Counts all reports retained for a Wall item."
  defdelegate count_item_reports(item_id), to: Query, as: :total_report_count

  @doc "Ends current CMS items when the public content changes."
  defdelegate mark_content_changed_in_transaction(target_type, target_id, operation_ref),
    to: Persist

  @doc "在内容变更事务内按文章批量失效当前告警。"
  defdelegate mark_articles_changed_batch_in_transaction(ids, operation_ref), to: Persist

  @doc "Marks open items for a permanently deleted CMS target while retaining their history."
  defdelegate mark_target_deleted_in_transaction(target_type, target_id, operation_ref),
    to: Persist

  @doc "Marks open items for permanently deleted CMS Articles in the owning transaction."
  defdelegate mark_articles_deleted_in_transaction(article_ids, operation_ref), to: Persist

  @doc "Marks open account items as ended when their target account is removed."
  defdelegate mark_account_target_deleted_in_transaction(target_type, target_id, operation_ref),
    to: Persist

  @doc "Resolves the open CMS item for one target and review scope."
  defdelegate resolve_target_in_transaction(target, resolution, operation_ref), to: Persist

  @doc "Replaces the complete AI opinion only when a matching open item exists."
  defdelegate replace_ai_opinion_in_transaction(attrs), to: Persist

  @doc "Resolves an AI item after its CMS owner clears the current suspicion."
  defdelegate resolve_from_cms_in_transaction(item_id, resolution, operation_ref), to: Persist
end
