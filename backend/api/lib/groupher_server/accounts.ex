defmodule GroupherServer.Accounts do
  @moduledoc """
  Public boundary for the Accounts Context.

      transport / job / another Context
        -> Accounts
        -> internal Accounts capability or owner

  Callers outside `GroupherServer.Accounts.*` must enter through this module.
  """

  alias __MODULE__.Query

  @doc "Scopes account discovery to registered users."
  defdelegate registered(), to: __MODULE__.Profiles.List

  @doc "Issues an installation-scoped anonymous posting credential."
  defdelegate issue_anonymous_session(widget, params),
    to: __MODULE__.AnonymousSessions,
    as: :issue

  @doc "Rotates an anonymous refresh secret."
  defdelegate rotate_anonymous_session(widget, params),
    to: __MODULE__.AnonymousSessions,
    as: :rotate

  @doc "Revokes one anonymous session."
  defdelegate revoke_anonymous_session(widget, params),
    to: __MODULE__.AnonymousSessions,
    as: :revoke

  @doc "Revokes anonymous credentials when an installation changes its trust boundary."
  defdelegate revoke_widget_sessions(widget_id),
    to: __MODULE__.AnonymousSessions,
    as: :revoke_installation

  @doc "Verifies the author and installation binding of a posting token."
  defdelegate verify_anonymous_submission(widget, token),
    to: __MODULE__.AnonymousSessions,
    as: :verify

  @doc "在发布事务内验证匿名会话，并按需锁定直至写入完成。"
  defdelegate verify_anonymous_submission(widget, token, lock?),
    to: __MODULE__.AnonymousSessions,
    as: :verify

  @doc "按当前根帖投影公开作者署名。"
  defdelegate public_author(user, installation, root), to: __MODULE__.PublicAuthor, as: :project

  @doc "声明公开身份检索能力。"
  defdelegate search_resources(), to: __MODULE__.Search.Directory

  @doc "按可信用途发现可访问的用户字段。"
  defdelegate search_capabilities(ctx), to: __MODULE__.Search.Directory

  @doc "执行用户目录分页。"
  defdelegate search(query, ctx, pagi), to: __MODULE__.Search.Directory

  @doc "按已授权范围返回用户建议。"
  defdelegate suggest(query, ctx), to: __MODULE__.Search.Directory

  @doc "Checks the digest and validity of an API credential."
  defdelegate verify_api_credential(raw_token), to: __MODULE__.Credentials, as: :verify_api

  @doc "Checks the digest and validity of an MCP credential."
  defdelegate verify_mcp_credential(raw_token), to: __MODULE__.Credentials, as: :verify_mcp

  @doc "Loads current grants for an already verified MCP delegation."
  defdelegate verify_mcp_delegation(binding), to: __MODULE__.Credentials

  @doc "Checks that the credential bound to an MCP OAuth grant is active."
  defdelegate check_mcp_authorization(binding), to: __MODULE__.Credentials

  @doc "Revokes the OAuth credential linked to a failed consent."
  defdelegate cancel_mcp_authorization(binding, request_id), to: __MODULE__.Credentials

  @doc "Returns the opaque Auth subject for a browser user."
  defdelegate delegation_subject(user), to: __MODULE__.Profiles

  @doc "Issues a secretless credential for a verified MCP consent."
  defdelegate issue_mcp_credential(user, binding, grants, request_id), to: __MODULE__.Credentials

  @doc "Creates a credential and its grants."
  defdelegate create_credential(mode, user, name, grants, expires_at, request_id),
    to: __MODULE__.Credentials,
    as: :create

  @doc "Adds a community grant to a credential."
  defdelegate add_credential_grant(
                credential,
                community,
                prepare_permissions,
                actor_id,
                request_id
              ),
              to: __MODULE__.Credentials,
              as: :add_grant

  @doc "Updates a community grant on a credential."
  defdelegate update_credential_grant(
                credential,
                community,
                prepare_permissions,
                actor_id,
                request_id
              ),
              to: __MODULE__.Credentials,
              as: :update_grant

  @doc "Revokes a community grant from a credential."
  defdelegate revoke_credential_grant(credential, community, actor_id, request_id),
    to: __MODULE__.Credentials,
    as: :revoke_grant

  @doc "Rotates a credential secret."
  defdelegate rotate_credential(credential, actor_id, request_id),
    to: __MODULE__.Credentials,
    as: :rotate

  @doc "Revokes a credential."
  defdelegate revoke_credential(credential, actor_id, request_id),
    to: __MODULE__.Credentials,
    as: :revoke

  @doc "Loads a credential with grants."
  defdelegate get_credential(id), to: __MODULE__.Credentials, as: :get

  @doc "Pages credentials visible to a browser user."
  defdelegate page_credentials(user_id, lord_ids, filters, pagi),
    to: __MODULE__.Credentials,
    as: :page

  defdelegate record_credential_management_audit(attrs),
    to: __MODULE__.Credentials,
    as: :record_management_audit

  @doc "Returns whether the credential has a grant for the community."
  defdelegate credential_grant?(credential_id, community_id),
    to: __MODULE__.Credentials,
    as: :grant?

  @doc "Returns authoritative user summaries through the Accounts Context boundary."
  @spec front_desk_user_summaries([pos_integer()]) :: {:ok, map()} | {:error, atom()}
  defdelegate front_desk_user_summaries(ids),
    to: GroupherServer.Accounts.FrontDesk,
    as: :user_summaries

  @doc "Creates an official session bounded by a trusted operational deadline."
  defdelegate profiles_create_bounded_browser_session(user, metadata, deadline),
    to: GroupherServer.Accounts.Profiles.BrowserSessions,
    as: :create_until

  @doc "Enriches a User collection with the viewer's follow state."
  defdelegate fans_mark_viewer_follow_status(result, viewer),
    to: GroupherServer.Accounts.Fans,
    as: :mark_viewer_follow_status

  @doc "按原关注实例批量复核收件人当前可见的站内事实。"
  defdelegate visible_follow_notices(recipient, candidates),
    to: GroupherServer.Accounts.Fans.MailboxAccess,
    as: :visible

  defdelegate direct_preferences(viewer), to: __MODULE__.Inbox
  defdelegate update_direct_preferences(viewer, command_id, params), to: __MODULE__.Inbox
  defdelegate inbox_summary(viewer), to: __MODULE__.Inbox, as: :summary
  defdelegate inbox_detail(viewer, id), to: __MODULE__.Inbox, as: :detail
  defdelegate inbox_page(viewer, stream, position), to: __MODULE__.Inbox, as: :page
  defdelegate confirm_inbox(viewer, reference), to: __MODULE__.Inbox, as: :confirm
  defdelegate confirm_all_inbox(viewer, stream, operation), to: __MODULE__.Inbox, as: :all

  @doc "Returns the Accounts Dataloader source used by the GraphQL adapter."
  @spec dataloader_source() :: Dataloader.Ecto.t()
  defdelegate dataloader_source(), to: Query

  @doc "Delegates GroupherServer.Accounts.Achievements.achieve/3 through the Accounts Context boundary."
  defdelegate achievements_achieve(arg1, arg2, arg3),
    to: GroupherServer.Accounts.Achievements,
    as: :achieve

  @doc "在可靠互动消费者事务中批量累加一个冻结作者的点赞奖励。"
  defdelegate achievements_credit_upvotes_in_transaction(user, count),
    to: GroupherServer.Accounts.Achievements,
    as: :credit_upvotes_in_transaction

  @doc "Delegates GroupherServer.Accounts.Achievements.paged_administered_communities/2 through the Accounts Context boundary."
  defdelegate page_administered_communities(arg1, arg2),
    to: GroupherServer.Accounts.Achievements,
    as: :paged_administered_communities

  @doc "Delegates GroupherServer.Accounts.CollectFolders.add_result/4 through the Accounts Context boundary."
  defdelegate add_article_to_collect_folder(arg1, arg2, arg3, arg4),
    to: GroupherServer.Accounts.CollectFolders,
    as: :add_result

  @doc "Delegates GroupherServer.Accounts.CollectFolders.create/2 through the Accounts Context boundary."
  defdelegate create_collect_folder(arg1, arg2),
    to: GroupherServer.Accounts.CollectFolders,
    as: :create

  @doc "永久脱离账号互动身份并清理已送达的互动通知。"
  defdelegate retire_interaction_identity(user_id),
    to: GroupherServer.Accounts.InteractionIdentity,
    as: :retire

  @doc "在互动身份脱离事务中移除账号的收藏夹及成员。"
  defdelegate detach_interaction_collections(user_id),
    to: GroupherServer.Accounts.CollectFolders,
    as: :detach_identity

  @doc "Delegates GroupherServer.Accounts.CollectFolders.delete/1 through the Accounts Context boundary."
  defdelegate delete_collect_folder(arg1),
    to: GroupherServer.Accounts.CollectFolders,
    as: :delete

  @doc "Delegates GroupherServer.Accounts.CollectFolders.paged_articles/3 through the Accounts Context boundary."
  defdelegate page_collect_folder_articles(arg1, arg2, arg3),
    to: GroupherServer.Accounts.CollectFolders,
    as: :paged_articles

  @doc "Delegates GroupherServer.Accounts.CollectFolders.paged_articles/4 through the Accounts Context boundary."
  defdelegate page_collect_folder_articles(arg1, arg2, arg3, arg4),
    to: GroupherServer.Accounts.CollectFolders,
    as: :paged_articles

  @doc "Delegates GroupherServer.Accounts.CollectFolders.paged/3 through the Accounts Context boundary."
  defdelegate page_collect_folders(arg1, arg2, arg3),
    to: GroupherServer.Accounts.CollectFolders,
    as: :paged

  @doc "Delegates GroupherServer.Accounts.CollectFolders.paged/4 through the Accounts Context boundary."
  defdelegate page_collect_folders(arg1, arg2, arg3, arg4),
    to: GroupherServer.Accounts.CollectFolders,
    as: :paged

  @doc "Delegates GroupherServer.Accounts.CollectFolders.remove_result/4 through the Accounts Context boundary."
  defdelegate remove_article_from_collect_folder(arg1, arg2, arg3, arg4),
    to: GroupherServer.Accounts.CollectFolders,
    as: :remove_result

  @doc "Delegates in-transaction collection-folder removal through the Accounts Context boundary."
  @spec collect_folders_remove_in_transaction(
          GroupherServer.Accounts.Model.CollectFolder.t(),
          atom(),
          GroupherServer.CMS.Model.ArticleBinding.t(),
          pos_integer()
        ) :: {:ok, map()} | {:error, term()}
  defdelegate collect_folders_remove_in_transaction(folder, thread, binding, user_id),
    to: GroupherServer.Accounts.CollectFolders,
    as: :remove_in_transaction

  @doc "Delegates GroupherServer.Accounts.CollectFolders.update/2 through the Accounts Context boundary."
  defdelegate update_collect_folder(arg1, arg2),
    to: GroupherServer.Accounts.CollectFolders,
    as: :update

  @doc "Delegates GroupherServer.Accounts.Fans.follow/2 through the Accounts Context boundary."
  defdelegate follow_user(arg1, arg2), to: GroupherServer.Accounts.Fans, as: :follow

  @doc "Delivers one typed Fans effect from a background worker."
  defdelegate fans_deliver_event(type, user_id, from_user_id),
    to: GroupherServer.Accounts.Fans.Effects,
    as: :deliver_event

  @doc "Delegates GroupherServer.Accounts.Fans.paged_followers/3 through the Accounts Context boundary."
  defdelegate page_followers(arg1, arg2, arg3),
    to: GroupherServer.Accounts.Fans,
    as: :paged_followers

  @doc "Delegates GroupherServer.Accounts.Fans.paged_followers/4 through the Accounts Context boundary."
  defdelegate page_followers(arg1, arg2, arg3, arg4),
    to: GroupherServer.Accounts.Fans,
    as: :paged_followers

  @doc "Delegates GroupherServer.Accounts.Fans.paged_followings/3 through the Accounts Context boundary."
  defdelegate page_followed_users(arg1, arg2, arg3),
    to: GroupherServer.Accounts.Fans,
    as: :paged_followings

  @doc "Delegates GroupherServer.Accounts.Fans.paged_followings/4 through the Accounts Context boundary."
  defdelegate page_followed_users(arg1, arg2, arg3, arg4),
    to: GroupherServer.Accounts.Fans,
    as: :paged_followings

  @doc "Delegates GroupherServer.Accounts.Fans.undo_follow/2 through the Accounts Context boundary."
  defdelegate unfollow_user(arg1, arg2), to: GroupherServer.Accounts.Fans, as: :undo_follow

  @doc "Delegates GroupherServer.Accounts.FrontDesk.fresh_user/1 through the Accounts Context boundary."
  defdelegate front_desk_fresh_user(arg1), to: GroupherServer.Accounts.FrontDesk, as: :fresh_user

  @doc "Delegates GroupherServer.Accounts.FrontDesk.user/1 through the Accounts Context boundary."
  defdelegate front_desk_user(arg1), to: GroupherServer.Accounts.FrontDesk, as: :user

  @doc """
  Delegates an explicitly configured User read through the Accounts Context boundary.

  ## Examples

      Accounts.front_desk_user("alice", mode: :internal, view: :default)
  """
  defdelegate front_desk_user(ref, opts), to: GroupherServer.Accounts.FrontDesk, as: :user

  @doc "Reloads one User and refreshes its cache through the Accounts FrontDesk seam."
  @spec front_desk_revalidate_user(String.t() | integer()) ::
          {:ok, struct()} | {:error, term()}
  defdelegate front_desk_revalidate_user(ref),
    to: GroupherServer.Accounts.FrontDesk.Revalidate,
    as: :user

  @doc "Reloads several Users and refreshes their cache through the Accounts FrontDesk seam."
  @spec front_desk_revalidate_users([String.t() | integer()]) ::
          {:ok, [struct()]} | {:error, term()}
  defdelegate front_desk_revalidate_users(refs),
    to: GroupherServer.Accounts.FrontDesk.Revalidate,
    as: :users

  @doc "Delegates GroupherServer.Accounts.Mailbox.invalidate_users/1 through the Accounts Context boundary."
  defdelegate mailbox_invalidate_users(arg1),
    to: GroupherServer.Accounts.Mailbox,
    as: :invalidate_users

  @doc "Delegates GroupherServer.Accounts.Mailbox.batch_update_status_in_transaction/1 through the Accounts Context boundary."
  defdelegate batch_mailbox_update_status_in_transaction(arg1),
    to: GroupherServer.Accounts.Mailbox,
    as: :batch_update_status_in_transaction

  @doc "Delegates GroupherServer.Accounts.Model.Embeds.UserMeta.default_meta/0 through the Accounts Context boundary."
  defdelegate model_embeds_user_meta_default_meta(),
    to: GroupherServer.Accounts.Model.Embeds.UserMeta,
    as: :default_meta

  @doc "Delegates GroupherServer.Accounts.Profiles.browser_sessions_for_ref/1 through the Accounts Context boundary."
  defdelegate page_browser_sessions_for_ref(arg1, pagi),
    to: GroupherServer.Accounts.Profiles,
    as: :browser_sessions_for_ref

  @doc "Delegates GroupherServer.Accounts.Profiles.default_community_suggestions/0 through the Accounts Context boundary."
  defdelegate list_default_community_suggestions(),
    to: GroupherServer.Accounts.Profiles,
    as: :default_community_suggestions

  @doc "Delegates GroupherServer.Accounts.Profiles.linked_oauth_accounts/1 through the Accounts Context boundary."
  defdelegate list_linked_oauth_accounts(arg1),
    to: GroupherServer.Accounts.Profiles,
    as: :linked_oauth_accounts

  @doc "Delegates GroupherServer.Accounts.Profiles.paged_users/2 through the Accounts Context boundary."
  defdelegate page_users(arg1, arg2),
    to: GroupherServer.Accounts.Profiles,
    as: :paged_users

  @doc "Delegates GroupherServer.Accounts.Profiles.paged_users/3 through the Accounts Context boundary."
  defdelegate page_users(arg1, arg2, arg3),
    to: GroupherServer.Accounts.Profiles,
    as: :paged_users

  @doc "Delegates GroupherServer.Accounts.Profiles.user/1 through the Accounts Context boundary."
  defdelegate user(arg1), to: GroupherServer.Accounts.Profiles, as: :user

  @doc """
  Validates a user report target within the caller's transaction.

  ## Examples

      Accounts.profiles_validate_report_target("1", 2)
  """
  defdelegate profiles_validate_report_target(target_id, reporter_id),
    to: GroupherServer.Accounts.Profiles.ReportTarget,
    as: :validate_in_transaction

  @doc "Delegates GroupherServer.Accounts.Profiles.user/2 through the Accounts Context boundary."
  defdelegate user(arg1, arg2), to: GroupherServer.Accounts.Profiles, as: :user

  @doc "Delegates contribution projection refresh through the Accounts Context boundary."
  defdelegate profiles_refresh_contributions(user_id, digest),
    to: GroupherServer.Accounts.Profiles,
    as: :refresh_contributions

  @doc "Delegates explicit Profile view tracking through the Accounts Context boundary."
  defdelegate track_profile_view(profile, viewer, classification, opts),
    to: GroupherServer.Accounts.ProfileViewTracker,
    as: :track

  @doc "Delegates Profile view dedupe cleanup through the Accounts Context boundary."
  defdelegate profile_view_tracker_cleanup_expired(),
    to: GroupherServer.Accounts.ProfileViewTracker,
    as: :cleanup_expired

  @doc "Delegates GroupherServer.Accounts.Profiles.refresh_browser_session/1 through the Accounts Context boundary."
  defdelegate refresh_browser_session(arg1),
    to: GroupherServer.Accounts.Profiles,
    as: :refresh_browser_session

  @doc "Delegates GroupherServer.Accounts.Profiles.revoke_browser_session_public/2 through the Accounts Context boundary."
  defdelegate revoke_browser_session_by_public_ref(arg1, arg2),
    to: GroupherServer.Accounts.Profiles,
    as: :revoke_browser_session_public

  @doc "Delegates GroupherServer.Accounts.Profiles.revoke_browser_session/1 through the Accounts Context boundary."
  defdelegate revoke_browser_session(arg1),
    to: GroupherServer.Accounts.Profiles,
    as: :revoke_browser_session

  @doc "Delegates seed-run browser session revocation through the Accounts Context."
  defdelegate profiles_revoke_seed_browser_session(arg1),
    to: GroupherServer.Accounts.Profiles,
    as: :revoke_seed_browser_session

  @doc "Delegates GroupherServer.Accounts.Profiles.revoke_other_browser_sessions_for_ref/1 through the Accounts Context boundary."
  defdelegate revoke_other_browser_sessions_for_ref(arg1),
    to: GroupherServer.Accounts.Profiles,
    as: :revoke_other_browser_sessions_for_ref

  @doc "Delegates GroupherServer.Accounts.Profiles.session_state/1 through the Accounts Context boundary."
  defdelegate session_state(arg1),
    to: GroupherServer.Accounts.Profiles,
    as: :session_state

  defdelegate sign_in_with_oauth(provider, metadata, ref, return_to),
    to: GroupherServer.Accounts.Profiles,
    as: :signin_oauth

  defdelegate complete_oauth_registration(ref, login, metadata),
    to: GroupherServer.Accounts.Profiles,
    as: :complete_oauth_registration

  defdelegate oauth_flows_cleanup_expired(),
    to: GroupherServer.Accounts.Profiles.OauthFlows,
    as: :cleanup_expired

  defdelegate oauth_registration_summary(ref),
    to: GroupherServer.Accounts.Profiles.OauthFlows,
    as: :registration_summary

  defdelegate start_oauth_link(user, attrs),
    to: GroupherServer.Accounts.Profiles.OauthLinks,
    as: :start

  defdelegate claim_oauth_link(user, ref, session, provider, nonce),
    to: GroupherServer.Accounts.Profiles.OauthLinks,
    as: :claim

  defdelegate record_verified_oauth_identity(user, ref, session, identity),
    to: GroupherServer.Accounts.Profiles.OauthLinks,
    as: :verified

  defdelegate oauth_link_summary(user, ref, session),
    to: GroupherServer.Accounts.Profiles.OauthLinks,
    as: :summary

  defdelegate cancel_oauth_link(user, ref, session),
    to: GroupherServer.Accounts.Profiles.OauthLinks,
    as: :cancel

  defdelegate confirm_oauth_link(user, ref, session, provider, provider_id),
    to: GroupherServer.Accounts.Profiles.OauthLinks,
    as: :confirm

  defdelegate list_oauth_providers(),
    to: GroupherServer.Accounts.Profiles.OauthProviders,
    as: :public_list

  @doc "Delegates GroupherServer.Accounts.Profiles.subscribed_communities/3 through the Accounts Context boundary."
  defdelegate page_subscribed_communities(arg1, arg2, arg3),
    to: GroupherServer.Accounts.Profiles,
    as: :subscribed_communities

  @doc "Delegates GroupherServer.Accounts.Profiles.unlink_oauth_identity/2 through the Accounts Context boundary."
  defdelegate unlink_oauth_identity(arg1, arg2),
    to: GroupherServer.Accounts.Profiles,
    as: :unlink_oauth_identity

  @doc "Delegates GroupherServer.Accounts.Profiles.update_profile/2 through the Accounts Context boundary."
  defdelegate update_profile(arg1, arg2),
    to: GroupherServer.Accounts.Profiles,
    as: :update_profile

  @doc "Delegates GroupherServer.Accounts.Profiles.update_subscribe_state/1 through the Accounts Context boundary."
  defdelegate profiles_update_subscribe_state(arg1),
    to: GroupherServer.Accounts.Profiles,
    as: :update_subscribe_state

  @doc "Delegates GroupherServer.Accounts.Publish.paged_articles/4 through the Accounts Context boundary."
  defdelegate page_published_articles(arg1, arg2, arg3, arg4),
    to: GroupherServer.Accounts.Publish,
    as: :paged_articles

  @doc "Delegates GroupherServer.Accounts.Publish.paged_articles/5 through the Accounts Context boundary."
  defdelegate page_published_articles(arg1, arg2, arg3, arg4, arg5),
    to: GroupherServer.Accounts.Publish,
    as: :paged_articles

  @doc "Pages published Comments through the Accounts Context boundary."
  defdelegate page_published_comments(user, thread, filter, pagi, viewer),
    to: GroupherServer.Accounts.Publish,
    as: :paged_comments

  @doc "Delegates GroupherServer.Accounts.Publish.update_states/2 through the Accounts Context boundary."
  defdelegate publish_update_states(arg1, arg2),
    to: GroupherServer.Accounts.Publish,
    as: :update_states

  @doc "Revalidates a user after its published-count projection commits."
  defdelegate publish_revalidate_user(arg1),
    to: GroupherServer.Accounts.Publish,
    as: :revalidate_user

  @doc "Delegates GroupherServer.Accounts.Search.user/1 through the Accounts Context boundary."
  defdelegate search_users(arg1), to: GroupherServer.Accounts.Search, as: :user

  @doc "Delegates GroupherServer.Accounts.Upvotes.paged_articles/3 through the Accounts Context boundary."
  defdelegate page_upvoted_articles(arg1, arg2, arg3),
    to: GroupherServer.Accounts.Upvotes,
    as: :paged_articles

  @doc "Delegates Accounts.Profiles.ErrorCat.account_login/0 through the Accounts Context boundary."
  defdelegate account_login_error(),
    to: GroupherServer.Accounts.Profiles.ErrorCat,
    as: :account_login

  @doc "Delegates Accounts.Profiles.ErrorCat.account_login/1 through the Accounts Context boundary."
  defdelegate account_login_error(arg1),
    to: GroupherServer.Accounts.Profiles.ErrorCat,
    as: :account_login

  @doc "在调用方事务中锁定并复核当前浏览器会话的登录时效。"
  defdelegate require_recent_browser_session(ref, user_id),
    to: GroupherServer.Accounts.Profiles.BrowserSessions,
    as: :require_recent

  @doc "Delegates Accounts.Profiles.BrowserSessions.active_for_user?/2 through the Accounts Context boundary."
  defdelegate profiles_browser_sessions_active_for_user?(arg1, arg2),
    to: GroupherServer.Accounts.Profiles.BrowserSessions,
    as: :active_for_user?

  @doc "Delegates Accounts.Profiles.ErrorCat.session_revoked/0 through the Accounts Context boundary."
  defdelegate session_revoked_error(),
    to: GroupherServer.Accounts.Profiles.ErrorCat,
    as: :session_revoked

  @doc "Delegates Accounts.Profiles.ErrorCat.session_revoked/1 through the Accounts Context boundary."
  defdelegate session_revoked_error(arg1),
    to: GroupherServer.Accounts.Profiles.ErrorCat,
    as: :session_revoked

  @doc "Delegates Accounts.Profiles.ErrorCat.current_session/0 through the Accounts Context boundary."
  defdelegate current_session_error(),
    to: GroupherServer.Accounts.Profiles.ErrorCat,
    as: :current_session

  @doc "Delegates Accounts.Profiles.ErrorCat.current_session/1 through the Accounts Context boundary."
  defdelegate current_session_error(arg1),
    to: GroupherServer.Accounts.Profiles.ErrorCat,
    as: :current_session

  @doc "Delegates Accounts.Profiles.ErrorCat.session_expired/0 through the Accounts Context boundary."
  defdelegate session_expired_error(),
    to: GroupherServer.Accounts.Profiles.ErrorCat,
    as: :session_expired

  @doc "Delegates Accounts.Profiles.ErrorCat.session_expired/1 through the Accounts Context boundary."
  defdelegate session_expired_error(arg1),
    to: GroupherServer.Accounts.Profiles.ErrorCat,
    as: :session_expired

  @doc "Delegates Accounts.Profiles.ErrorCat.account_blocked/1 through the Accounts Context boundary."
  defdelegate account_blocked_error(arg1),
    to: GroupherServer.Accounts.Profiles.ErrorCat,
    as: :account_blocked

  @doc "Delegates Accounts.Profiles.ErrorCat.session_unavailable/1 through the Accounts Context boundary."
  defdelegate session_unavailable_error(arg1),
    to: GroupherServer.Accounts.Profiles.ErrorCat,
    as: :session_unavailable

  @doc "Delegates Accounts.Profiles.ErrorCat.invalid_browser_access_claims/1 through the Accounts Context boundary."
  defdelegate invalid_browser_access_claims_error(arg1),
    to: GroupherServer.Accounts.Profiles.ErrorCat,
    as: :invalid_browser_access_claims

  @doc "Delegates Accounts.Profiles.ErrorCat.not_exist/0 through the Accounts Context boundary."
  defdelegate profiles_error_cat_not_exist(),
    to: GroupherServer.Accounts.Profiles.ErrorCat,
    as: :not_exist

  @doc "Delegates Accounts.Profiles.ErrorCat.not_exist/1 through the Accounts Context boundary."
  defdelegate profiles_error_cat_not_exist(arg1),
    to: GroupherServer.Accounts.Profiles.ErrorCat,
    as: :not_exist
end
