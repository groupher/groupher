defmodule GroupherServer.CMS.Gate.Const do
  @moduledoc """
  Closed authorization vocabulary owned by CMS Gate.

      CMS policy request -> Gate.Const -> scope and access decision
  """

  use GroupherServer.Const

  enum gate_action do
    [
      read: :read,
      read_draft: :read_draft,
      list: :list,
      read_insights: :read_insights,
      update: :update,
      dashboard_update: :dashboard_update,
      dashboard_theme_update: :dashboard_theme_update,
      dashboard_rss_update: :dashboard_rss_update,
      category_create: :category_create,
      category_update: :category_update,
      category_delete: :category_delete,
      category_set: :category_set,
      category_unset: :category_unset,
      publish: :publish,
      create_comment: :create_comment,
      reply_comment: :reply_comment,
      request_destroy: :request_destroy,
      manage_docs: :manage_docs,
      docs_queue_preview: :docs_queue_preview,
      docs_queue_write: :docs_queue_write,
      docs_queue_approve: :docs_queue_approve,
      docs_queue_configure: :docs_queue_configure,
      docs_queue_publish: :docs_queue_publish,
      community_article_trash_read: :community_article_trash_read,
      docs_history_read: :docs_history_read,
      docs_trash_purge: :docs_trash_purge,
      restore: :restore,
      schedule_destroy: :schedule_destroy,
      cancel_destroy: :cancel_destroy,
      destroy: :destroy
    ]
  end

  enum gate_error do
    [
      scope_root_mismatch: :scope_root_mismatch,
      scope_binding_conflict: :scope_binding_conflict,
      scope_context_missing: :scope_context_missing,
      unknown_policy_mode: :unknown_policy_mode,
      scope_policy_actor_mismatch: :scope_policy_actor_mismatch
    ]
  end
end
