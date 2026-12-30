defmodule GroupherServer.CMS do
  @moduledoc """
  Public boundary for the CMS Context.

      transport / job / another Context
        -> CMS
        -> internal CMS capability or owner

  Callers outside `GroupherServer.CMS.*` must enter through this module.
  """

  require GroupherServer.CMS.Artiment.Const
  require GroupherServer.CMS.Artiment.Threads
  require GroupherServer.CMS.Dashboard.KanbanBoards

  alias __MODULE__.{ArticlePath, Comments, EmotionFormatter, ErrorCat, Insights, Query}
  alias __MODULE__.Import
  alias __MODULE__.Import.ServicePrincipal

  @doc """
  在原实例事务中读取已核验的连续标签修订。

  ## Examples

      CMS.post_topic_tag_history_in_transaction(publication_ref)
  """
  defdelegate post_topic_tag_history_in_transaction(ref),
    to: __MODULE__.Articles.Tags.MatchFacts,
    as: :history

  @doc "读取并核对指向原 Post 首发的恢复证据。"
  defdelegate recover_post_subscription_source(registry, event),
    to: __MODULE__.Articles.PostRecovery,
    as: :recover_source

  @doc "核验话题恢复的原首发、恢复版本与截止，选版链由话题模块复核。"
  defdelegate recover_post_topic_source(registry, event),
    to: __MODULE__.Articles.PostRecovery,
    as: :recover_topic_source

  @doc "核验原 Post 首发的恢复截止。"
  defdelegate verify_post_subscription_recovery_deadline(root),
    to: __MODULE__.Articles.PostRecovery,
    as: :within_deadline

  @doc "核验 Post 订阅首次交付的连续资格。"
  defdelegate post_subscription_first_delivery_boundary(evidence),
    to: __MODULE__.Articles.PostPublicationScan,
    as: :first_delivery_boundary

  @doc "在邮件授权复核后核对单条直接来源及收件人的当前权限。"
  def verify_direct_email_source(recipient, row) do
    __MODULE__.DirectEmailAccess.verify(recipient, row)
  end

  @doc "在收件人锁内按评论原发生、角色和提及凭据复核当前权限。"
  defdelegate comment_inbox_proofs(recipient, rows),
    to: __MODULE__.Comments.NoticeAccess,
    as: :visible

  @doc "按原 P1、R 和 Match 核对同一收件人的站内资格与定位。"
  defdelegate post_inbox_proofs(recipient, rows),
    to: __MODULE__.Articles.PostInboxAccess,
    as: :proofs

  @doc "按原编辑 R 的持久事件确定文章编辑候选。"
  defdelegate article_edit_inbox_notice_ids(recipient, rows),
    to: __MODULE__.Articles.EditMention,
    as: :inbox_notice_ids

  @doc "按首发原社区边界冻结提及收件人。"
  defdelegate capture_mention_audience(site_id, boundary, recipients),
    to: __MODULE__.Articles.MentionAudience,
    as: :publication

  @doc "复核同一首发原成员实例。"
  defdelegate verify_mention_audience(fact, proof),
    to: __MODULE__.Articles.MentionAudience,
    as: :verify

  @doc "按发起 Post 的原选版合并引用、话题和提及。"
  defdelegate reconcile_reference_subscription_in_transaction(source, recipient),
    to: __MODULE__.Mentions.SubscriptionInbox,
    as: :reconcile

  @doc "核对原引用是否仍在同一实例内，避免复用撤销前的列表。"
  defdelegate verify_reference_inbox_versions(versions),
    to: __MODULE__.Mentions.SubscriptionInbox,
    as: :verify_versions

  @doc "按本人原引用 Match 区分独立订阅理由。"
  defdelegate reference_inbox_reasons(recipient, rows),
    to: __MODULE__.Mentions.SubscriptionInbox,
    as: :reasons

  @doc "按原发起 Post 的选版及两端连续范围复核引用订阅。"
  defdelegate reference_inbox_proofs(recipient, rows),
    to: __MODULE__.Articles.EditTopicAccess,
    as: :reference_proofs

  @doc "按原 Ticket 活动和收件人合并角色与订阅。"
  defdelegate reconcile_ticket_subscription_in_transaction(source, recipient),
    to: __MODULE__.Tickets.NoticeDelivery,
    as: :reconcile_subscription

  @doc "按封存 Doc 原选版合并订阅与直接提及。"
  defdelegate reconcile_doc_subscription_in_transaction(source, recipient),
    to: __MODULE__.DocTree.Publish.SubscriptionInbox,
    as: :reconcile

  @doc "按封存成员与连续绑定区分 Doc 订阅候选。"
  defdelegate doc_subscription_notice_ids(rows),
    to: __MODULE__.DocTree.Publish.SubscriptionInbox,
    as: :notice_ids

  @doc "复核 Doc 原选版订阅理由和当前读取范围。"
  defdelegate doc_subscription_inbox_proofs(recipient, rows),
    to: __MODULE__.DocTree.Publish.SubscriptionInbox,
    as: :proofs

  @doc "核验本人编辑话题原 Match、连续授权与当前文章位置。"
  defdelegate article_edit_topic_proofs(recipient, rows),
    to: __MODULE__.Articles.EditTopicAccess,
    as: :proofs

  @doc "在收件人锁内复核原编辑证据和所在范围。"
  def article_edit_inbox_proofs(recipient, rows) do
    if __MODULE__.Articles.EditMention.enabled?() do
      __MODULE__.Articles.EditMention.proofs(recipient, rows, nil)
    else
      {:error, :unavailable}
    end
  end

  @doc "在收件人锁内核对原解答范围的社区版本。"
  defdelegate solution_inbox_scope_versions(candidates),
    to: __MODULE__.Comments.SolutionInboxAccess,
    as: :scope_versions

  @doc "按收件人当前 Gate 核准原解答来源。"
  defdelegate solution_inbox_viewer_proofs(recipient, proofs),
    to: __MODULE__.Comments.SolutionInboxAccess,
    as: :visible

  @doc """
  在隔离请求装配内校验持久原发生和原收件人。

  ## Examples

      CMS.verify_request_inbox_sources(recipient_id, candidates)
  """
  def verify_request_inbox_sources(recipient, rows) do
    if __MODULE__.RequestFacts.enabled?() do
      __MODULE__.RequestFacts.verify_inbox(recipient, rows)
    else
      {:ok, :outside}
    end
  end

  @doc "收件人锁内按原 Ticket 发生和本人原角色核对当前授权。"
  defdelegate ticket_inbox_proofs(recipient, rows),
    to: __MODULE__.Tickets.NoticeAccess,
    as: :visible

  @doc "收件人锁内核实原互动与当前可读范围。"
  defdelegate interaction_inbox_proofs(recipient, rows),
    to: __MODULE__.Interactions.InboxAccess,
    as: :visible

  @doc "按本人关闭操作复核原评论及回复来源。"
  defdelegate direct_comment_preference_closed_in_transaction(
                recipient,
                operation,
                previous_generation
              ),
              to: __MODULE__.Comments.NoticeFact,
              as: :preference_closed_in_transaction

  @doc "批量读取原 Post 首发与当前公开状态，不取得文章写锁。"
  defdelegate read_post_publication_proofs(occurrence_refs),
    to: __MODULE__.Articles.PostPublications,
    as: :verify

  @doc "按原首发及受信收件人批量读取提及实例和终局。"
  defdelegate publication_mention_receipts(pairs), to: __MODULE__.Mentions

  if Application.compile_env(:groupher_server, :env) == :test do
    @doc "仅在隔离事务中按发生边界发现原成员实例。"
    defdelegate discover_isolated_memberships(community, occurrence_ref, user_ids),
      to: __MODULE__.Communities.MembershipProof,
      as: :discover_in_transaction

    @doc "隔离待发确认前核对原实例。expected 为用户 ID 到原成员实例 ID 的映射。"
    defdelegate verify_isolated_memberships(community, occurrence_ref, expected),
      to: __MODULE__.Communities.MembershipProof,
      as: :verify_in_transaction

    @doc "仅核对隔离已交付历史的当前成员条件。"
    defdelegate current_isolated_memberships(community, user_ids),
      to: __MODULE__.Communities.MembershipProof,
      as: :current_in_transaction
  end

  @doc "从已授权的选定版本提取指定字段。"
  defdelegate project(source, fields), to: __MODULE__.FrontDesk

  @doc "按可信逻辑实例枚举文章及评论完整键。"
  defdelegate scan_keys(page, ctx), to: __MODULE__.SearchArtiments.Documents

  @doc "批量读取公开选版及明确的撤回、删除状态。"
  defdelegate documents(keys, ctx), to: __MODULE__.SearchArtiments.Documents

  @doc "批量确认隔离索引的文章候选，复用结构查询的公开 Gate 与显式筛选。"
  defdelegate confirm_search_articles(query, ctx, candidates),
    to: __MODULE__.SearchArtiments.Structured

  @doc "批量确认隔离索引的评论候选和当前正文版本。"
  defdelegate confirm_search_comments(query, ctx, candidates),
    to: __MODULE__.SearchArtiments.CommentCandidates,
    as: :confirm

  @doc "声明当前已验证的 Post 直接匹配字段。"
  defdelegate direct_match_fields(), to: __MODULE__.SearchArtiments.Structured

  @doc "读取 Post 直接匹配的显式字段状态。"
  defdelegate direct_match_statuses(), to: __MODULE__.SearchArtiments.Structured

  @doc "在同一公开 Post 绑定上核对条件和实际输入。"
  defdelegate match_post_conditions(resource, conditions, ctx),
    to: __MODULE__.SearchArtiments.Structured

  @doc false
  defdelegate search_rebuild_scopes(after_id, size), to: __MODULE__.SearchArtiments.RebuildSource

  @doc false
  defdelegate search_rebuild_batch(scope, after_key, size),
    to: __MODULE__.SearchArtiments.RebuildSource

  @doc "声明社区目录检索能力。"
  defdelegate search_resources(), to: __MODULE__.Communities.Search

  @doc "按当前社区可见性发现检索范围。"
  defdelegate search_capabilities(ctx), to: __MODULE__.Communities.Search

  @doc "执行社区目录分页。"
  defdelegate search(query, ctx, pagi), to: __MODULE__.Communities.Search

  @doc "返回已授权社区建议。"
  defdelegate suggest(query, ctx), to: __MODULE__.Communities.Search

  @doc "读取 Analysis 尚未交接或入账的最早互动时间查询。"
  defdelegate interaction_analysis_pending_query(article_id, type, emotion),
    to: GroupherServer.CMS.Outbox.InteractionQueue,
    as: :analysis_pending_query

  @doc "供 Analysis 确认可靠来源是否仍在留存窗口中。"
  defdelegate interaction_source_identity_query(),
    to: GroupherServer.CMS.Outbox.InteractionQueue,
    as: :source_identity_query

  @doc "执行一个登记的互动消费角色。"
  defdelegate consume_interaction(role),
    to: GroupherServer.CMS.Outbox.InteractionConsumer,
    as: :run

  @doc "后台运行一次可靠互动源事件批量派发。"
  defdelegate dispatch_interaction_events(),
    to: GroupherServer.CMS.Outbox.InteractionDispatcher,
    as: :run_background

  @doc """
  Builds the public interaction fact query for an article or an individual comment.

  ## Examples

      CMS.current_interaction_facts(community.id, {:article, :post, post.id})
  """
  defdelegate current_interaction_facts(community_id, source),
    to: __MODULE__.Insights.InteractionFacts,
    as: :facts

  @doc "清除账号脱离时的互动 Fact 与可擦除源身份。"
  defdelegate detach_interaction_identity(user_id),
    to: GroupherServer.CMS.Interactions,
    as: :detach_identity

  @doc """
  按社区授权读取日志列表、统计或详情。

  ## Examples

      logs_read(community, actor, :list, filter, scope)
  """
  defdelegate logs_read(community, actor, action, filter, scope),
    to: GroupherServer.CMS.Logs.Workflow,
    as: :read

  @doc "按稳定社区引用重新校验可读身份，载入当前日志权限事实。"
  defdelegate log_search_scope(actor, ref), to: __MODULE__.Logs.Workflow, as: :search_scope

  @doc "按当前社区以及日志权限读取发现或证据。"
  defdelegate logs_findings(community, actor, action, options, scope),
    to: GroupherServer.CMS.Logs.Workflow,
    as: :findings

  @doc "批量查询给定时点的命令回执确认与身份留存状态。"
  defdelegate command_receipt_outcomes(keys, as_of),
    to: __MODULE__.Command.Receipt.Outcomes,
    as: :read

  @doc "读取用户当前担任 Lord 的社区。"
  def lord_communities(user_id) do
    {:ok, __MODULE__.Communities.Admins.Lords.communities(user_id)}
  end

  @doc "读取用户当前担任 Lord 的社区 ID。"
  def lord_community_ids(user_id) do
    {:ok, __MODULE__.Communities.Admins.Lords.community_ids(user_id)}
  end

  @doc "检查用户是否为指定社区的 Lord。"
  def community_lord?(user_id, community_id) do
    {:ok, __MODULE__.Communities.Admins.Lords.member?(user_id, community_id)}
  end

  @doc "Consumes one Widget read from a shared request quota."
  defdelegate consume_widget_quota(type, key), to: __MODULE__.Widgets.Quota, as: :consume

  @doc "Expires completed Widget uploads abandoned for seven days and queues object cleanup."
  defdelegate expire_widget_uploads(now), to: __MODULE__.Assets.WidgetUploads, as: :expire

  @doc "Removes expired Widget quota counters."
  defdelegate cleanup_widget_quota(), to: __MODULE__.Widgets.Quota, as: :cleanup

  @doc "Reads the default public Widget view and its community presentation."
  defdelegate widget_bootstrap(community), to: __MODULE__.Widgets.Content, as: :bootstrap

  @doc "Reads one enabled public Widget view."
  defdelegate widget_content(community, view), to: __MODULE__.Widgets.Content, as: :view

  @doc "Resolves an enabled installation for a registered origin."
  defdelegate resolve_widget_installation(id, origin), to: __MODULE__.Widgets, as: :resolve

  @doc "读取讨论中当前读者可见的附件引用。"
  defdelegate submission_attachments(root, community, reader),
    to: __MODULE__.Widgets.Discussion,
    as: :attachments

  @doc "读取发言的管理员环境信息。"
  defdelegate widget_environment(root, comment, community, reader),
    to: __MODULE__.Widgets.Discussion,
    as: :environment

  @doc "读取主帖首条可见短评。"
  defdelegate widget_annotation_summary(root, community, reader),
    to: __MODULE__.Widgets.Discussion,
    as: :post_summary

  @doc "列出有审核权限的管理员可处置的条目。"
  defdelegate widget_management_items(root, community, user),
    to: __MODULE__.Widgets.Discussion,
    as: :management_items

  @doc "记录一次条目移除或恢复。"
  defdelegate moderate_widget_item(root, community, user, args),
    to: __MODULE__.Widgets.Discussion,
    as: :moderate_item

  @doc "列出允许恢复的 Widget 回复。"
  defdelegate recoverable_widget_replies(root, community, reader),
    to: __MODULE__.Widgets.Discussion,
    as: :recoverable_replies

  @doc "读取整帖可见标注。"
  defdelegate page_annotations(root, community, reader),
    to: __MODULE__.Widgets.Discussion,
    as: :annotations

  @doc "读取宿主定位及筛选需要的讨论条目。"
  defdelegate widget_locator_items(target, reader, installation, origin, slug),
    to: __MODULE__.Widgets.Discussion,
    as: :locator_items

  @doc "兑换定位引用并按当前读者重新验证。"
  defdelegate resolve_widget_locator(reference, installation, origin, reader),
    to: __MODULE__.Widgets.Discussion,
    as: :resolve_locator

  @doc "按发言与读者查找单份附件。"
  defdelegate submission_attachment(root, community, reader, owner, reference),
    to: __MODULE__.Widgets.Discussion,
    as: :attachment

  @doc "读取已授权的原图或缩略图。"
  defdelegate annotation_image(root, community, reader, annotation, variant),
    to: __MODULE__.Widgets.Discussion,
    as: :image

  @doc "列出作者在所属发言中可编辑的条目。"
  defdelegate widget_editor_items(user, community, target),
    to: __MODULE__.Widgets.ItemEdits,
    as: :list

  @doc "为已获授权的条目替换签发上传许可。"
  defdelegate prepare_widget_item_upload(user, community, target, type, id, command_id, file),
    to: __MODULE__.Widgets.ItemEdits,
    as: :upload

  @doc "计算编辑器中可调整的截图选区。"
  defdelegate widget_editor_region(anchor), to: __MODULE__.Widgets.ItemEdits, as: :editor_region

  @doc "验证同源注册账号并按需签发投稿凭据。"
  defdelegate widget_posting_account(installation, origin, cookie, issue?),
    to: __MODULE__.Widgets.PostingCredentials,
    as: :account

  @doc "验证宿主同源账号的阅读身份。"
  defdelegate widget_browser_reader(cookie),
    to: __MODULE__.Widgets.PostingCredentials,
    as: :browser_reader

  @doc "为已授权的附件生成短期交付链接。"
  defdelegate asset_attachment_read_url(asset),
    to: __MODULE__.Assets.Capability,
    as: :attachment_read_url

  @doc "为已授权的图像版本生成短期交付链接。"
  defdelegate asset_image_read_url(asset, version, ttl),
    to: __MODULE__.Assets.Capability,
    as: :image_read_url

  @doc "创建属于发言命令及投稿作者的临时上传。"
  defdelegate create_widget_upload_intent(installation, origin, token, command_id, file),
    to: __MODULE__.Assets.Upload,
    as: :create_widget_intent

  @doc "在安装所属社区发布已验证的 Post。"
  defdelegate publish_widget_post(
                id,
                origin,
                token,
                path,
                category,
                body,
                command,
                annotations,
                attachments,
                environment,
                visibility
              ), to: __MODULE__.Widgets.Submissions, as: :publish_widget_post

  @doc "在安装内的 Post 或 Comment 上发布回复。"
  defdelegate publish_widget_reply(id, origin, token, params),
    to: __MODULE__.Widgets.Submissions,
    as: :publish_widget_reply

  @doc "批量读取 Widget 作者署名。"
  defdelegate widget_content_authors(owner, ids),
    to: __MODULE__.Widgets.Submissions,
    as: :content_authors

  @doc "读取编辑者可见的主帖副本短评。"
  defdelegate widget_working_copy_notes(scope, ids),
    to: __MODULE__.Widgets.Query,
    as: :working_copy_notes

  @doc "批量读取发言来源站点名称。"
  defdelegate widget_site_names(owner, ids), to: __MODULE__.Widgets.Query, as: :site_names

  @doc "返回 Widget 投稿正文的社区长度限制。"
  def widget_body_limits do
    %{min: __MODULE__.Artiment.Config.min_length(), max: __MODULE__.Artiment.Config.max_length()}
  end

  @doc "Batch-loads Widget creation provenance without exposing submission details."
  defdelegate widget_submission_sources(owner, ids),
    to: __MODULE__.Widgets.Query,
    as: :submission_sources

  @doc "Projects the saved Widget appearance and the community theme colors."
  defdelegate widget_appearance(installation, community),
    to: __MODULE__.Widgets.Appearance,
    as: :project

  @doc "Checks the Widget public identifier wire format."
  defdelegate valid_widget_public_id?(id), to: __MODULE__.Widgets, as: :valid_public_id?

  @doc "Reads the installation settings as the current community Lord."
  defdelegate widget_installation(community, user), to: __MODULE__.Widgets, as: :settings

  @doc "Creates or updates this community's installation and records the management change."
  defdelegate save_widget_installation(community, user, args), to: __MODULE__.Widgets, as: :save

  @doc "Replaces the specified installation ID and invalidates the previous one."
  defdelegate rotate_widget_installation(community, user, id), to: __MODULE__.Widgets, as: :rotate

  @doc "Redeems one bounded acceptance credential for the trusted Auth service."
  defdelegate redeem_production_seed_login(credential, metadata),
    to: GroupherServer.CMS.ProductionSeed.Logins,
    as: :redeem

  @doc "Checks and holds current Lord authority in the caller's write transaction."
  defdelegate lock_community_lord_memberships(user_id, community_ids),
    to: GroupherServer.CMS.Communities.Admins.Lords,
    as: :lock_memberships

  @doc "Returns candidate Users for a Community Admin invitation."
  defdelegate search_community_admin_candidates(community_ref, name, actor),
    to: GroupherServer.CMS.Communities.Admins,
    as: :candidates

  @doc "Pages Community Admins with their current Passport permissions."
  defdelegate page_community_admins(community_ref, pagi, actor),
    to: GroupherServer.CMS.Communities.Admins,
    as: :page_admins

  @doc "Pages readable Community Admin memberships."
  defdelegate page_community_admin_memberships(community_ref, filter, pagi, actor),
    to: GroupherServer.CMS.Communities.Admins,
    as: :page_members

  @doc "Pages Community Admin requests visible to the actor."
  defdelegate page_community_admin_requests(community_ref, pagi, actor),
    to: GroupherServer.CMS.Communities.Admins,
    as: :page_requests

  @doc "按原社区范围和当前权限读取单个管理员请求。"
  defdelegate community_admin_request_detail(request_id, community_id, actor),
    to: GroupherServer.CMS.Communities.Admins,
    as: :request_detail

  @doc "核对管理员请求事件与原社区的归属，返回稳定社区标识。"
  defdelegate community_admin_request_scope(request_id, community_slug),
    to: GroupherServer.CMS.Communities.Admins,
    as: :request_scope

  @doc "在收件人锁内验证管理员请求创建通知的持久证明。"
  defdelegate verify_community_admin_request_creation(
                id,
                community_id,
                revision,
                recipient,
                action
              ),
              to: GroupherServer.CMS.Communities.Admins.Requests.InboxAccess,
              as: :verify_creation

  @doc "在隔离收件箱中批量复核管理员请求的原始事实及当前准入。"
  defdelegate community_admin_inbox_proofs(viewer, occurrences),
    to: GroupherServer.CMS.Communities.Admins.Requests.InboxAccess,
    as: :proofs

  @doc "Creates a Community Admin invite or application."
  defdelegate create_community_admin_request(
                community_ref,
                subject_login,
                type,
                permissions,
                actor,
                command_id
              ),
              to: GroupherServer.CMS.Communities.Admins,
              as: :create

  @doc "Decides a Community Admin request."
  defdelegate decide_community_admin_request(
                request_id,
                revision,
                decision,
                permissions,
                actor,
                command_id
              ),
              to: GroupherServer.CMS.Communities.Admins,
              as: :decide

  @doc "Cancels a Community Admin request."
  defdelegate cancel_community_admin_request(request_id, revision, actor, command_id),
    to: GroupherServer.CMS.Communities.Admins,
    as: :cancel

  @doc "Updates a Community Admin's Passport permissions."
  defdelegate update_community_admin_permissions(
                community_ref,
                member_id,
                revision,
                permissions,
                actor,
                command_id
              ),
              to: GroupherServer.CMS.Communities.Admins,
              as: :update_permissions

  @doc "Removes a Community Admin membership."
  defdelegate remove_community_admin(community_ref, member_id, revision, actor, command_id),
    to: GroupherServer.CMS.Communities.Admins,
    as: :remove

  @doc "Leaves the actor's Community Admin membership."
  defdelegate leave_community_admin_role(community_ref, revision, actor, command_id),
    to: GroupherServer.CMS.Communities.Admins,
    as: :leave

  @doc "Returns the current actor's Community Admin membership."
  defdelegate current_community_admin_membership(community_ref, actor),
    to: GroupherServer.CMS.Communities.Admins,
    as: :current

  @doc "Lists the authenticated actor's own Community Admin memberships."
  defdelegate list_own_community_admin_memberships(actor),
    to: GroupherServer.CMS.Communities.Admins,
    as: :list_own_memberships

  @doc "Lists the actor's own pending Community Admin requests."
  defdelegate list_own_pending_community_admin_requests(actor),
    to: GroupherServer.CMS.Communities.Admins,
    as: :list_own_pending_requests

  @doc "Checks whether the actor can manage Community Admins."
  defdelegate check_community_admin_management_access(community_ref, actor),
    to: GroupherServer.CMS.Communities.Admins,
    as: :management_allowed

  @doc "Pages Article co-authors visible to an authorized manager."
  defdelegate page_article_co_authors(article_id, actor, pagi),
    to: GroupherServer.CMS.Articles.CoAuthors,
    as: :members

  @doc "Searches Article co-author invitation candidates."
  defdelegate search_article_co_author_candidates(article_id, actor, name),
    to: GroupherServer.CMS.Articles.CoAuthors,
    as: :candidates

  @doc "Pages Article co-author requests visible to the actor."
  defdelegate page_article_co_author_requests(article_id, actor, pagi),
    to: GroupherServer.CMS.Articles.CoAuthors,
    as: :requests

  @doc "按当前文章访问与请求身份读取共同作者请求。"
  defdelegate article_co_author_request_detail(request_id, actor),
    to: GroupherServer.CMS.Articles.CoAuthors,
    as: :request_detail

  @doc "核对共同作者请求事件与原文章的归属。"
  defdelegate article_co_author_request_scope(request_id, article_id),
    to: GroupherServer.CMS.Articles.CoAuthors,
    as: :request_scope

  @doc """
  为隔离收件箱复核原请求并取社区修订。

  ## Examples

      CMS.article_co_author_inbox_proofs(viewer, [{request_id, revision, :created}])
  """
  defdelegate article_co_author_inbox_proofs(viewer, occurrences),
    to: GroupherServer.CMS.Articles.CoAuthors,
    as: :inbox_request_proofs

  @doc """
  在原读取事务中复核已签发的社区修订。

  ## Examples

      CMS.verify_article_inbox_community_versions(%{community_id => version})
  """
  defdelegate verify_article_inbox_community_versions(versions),
    to: GroupherServer.CMS.Articles.CoAuthors,
    as: :verify_community_versions

  @doc "在全局权限写事务中复核审核读取权对共同作者请求的影响。"
  defdelegate change_co_author_review_permission(
                user_id,
                scope,
                before,
                after_permissions,
                change
              ),
              to: GroupherServer.CMS.Articles.CoAuthors.ReviewAccess,
              as: :change_permission

  @doc "Lists the authenticated actor's own Article co-author memberships."
  defdelegate list_own_article_co_author_memberships(actor),
    to: GroupherServer.CMS.Articles.CoAuthors,
    as: :list_own_memberships

  @doc "Lists pending Article co-author requests initiated or received by the actor."
  defdelegate list_own_pending_article_co_author_requests(actor),
    to: GroupherServer.CMS.Articles.CoAuthors,
    as: :list_own_pending_requests

  @doc "Returns the actor's effective Article permissions."
  defdelegate current_article_co_author_permissions(article_id, actor),
    to: GroupherServer.CMS.Articles.CoAuthors,
    as: :permissions

  @doc "Rejects legacy Article WorkingCopy access for a current co-author."
  defdelegate reject_co_author_working_copy_access(article, actor),
    to: GroupherServer.CMS.Articles.CoAuthors,
    as: :reject_member_working_copy_access

  @doc "Creates an Article co-author invitation or application."
  defdelegate create_article_co_author_request(
                article_id,
                subject_login,
                type,
                permissions,
                actor,
                command_id
              ),
              to: GroupherServer.CMS.Articles.CoAuthors,
              as: :create_request

  @doc "Decides a revisioned Article co-author request."
  defdelegate decide_article_co_author_request(
                request_id,
                revision,
                decision,
                permissions,
                actor,
                command_id
              ),
              to: GroupherServer.CMS.Articles.CoAuthors,
              as: :decide_request

  @doc "Cancels a pending Article co-author request."
  defdelegate cancel_article_co_author_request(request_id, revision, actor, command_id),
    to: GroupherServer.CMS.Articles.CoAuthors,
    as: :cancel_request

  @doc "Replaces one Article co-author's permissions."
  defdelegate update_article_co_author_permissions(
                article_id,
                member_id,
                revision,
                permissions,
                actor,
                command_id
              ),
              to: GroupherServer.CMS.Articles.CoAuthors,
              as: :update_permissions

  @doc "Removes one Article co-author membership."
  defdelegate remove_article_co_author(
                article_id,
                member_id,
                revision,
                actor,
                command_id
              ),
              to: GroupherServer.CMS.Articles.CoAuthors,
              as: :remove_member

  @doc "Leaves the actor's Article co-author membership."
  defdelegate leave_article_co_author_role(article_id, revision, actor, command_id),
    to: GroupherServer.CMS.Articles.CoAuthors,
    as: :leave_member

  @doc "Builds the public Community query used by relation-backed collections."
  defdelegate communities_public_query(), to: GroupherServer.CMS.Communities, as: :public_query

  @doc "按当前查看者的成员资格和社区生命周期生成列表范围。"
  defdelegate communities_public_query(viewer),
    to: GroupherServer.CMS.Communities,
    as: :public_query

  @doc "Defines a typed CMS command Confirmation through the public CMS contract."
  defmacro command_confirmation(opts) do
    quote do
      use GroupherServer.CMS.Command.ConfirmationDefinition, unquote(opts)
    end
  end

  @doc "Authorizes a canonical interaction resource inside the caller-owned gate stage."
  @spec authorize_interaction_in_transaction(term(), atom(), struct()) ::
          {:ok, struct()} | {:error, term()}
  defdelegate authorize_interaction_in_transaction(actor, action, resource),
    to: GroupherServer.CMS.Gate,
    as: :check_interaction_in_transaction

  @doc """
  Checks canonical resource access through the existing CMS Gate policy.

  ## Examples

      CMS.check_resource_access(actor, :edit, comment)
      #=> {:ok, canonical_comment} | {:error, %CMS.Gate.Decision{}}
  """
  @spec check_resource_access(term(), atom(), term()) :: {:ok, term()} | {:error, term()}
  defdelegate check_resource_access(actor, action, resource),
    to: GroupherServer.CMS.Gate,
    as: :access_check

  @doc "核对同次 Post 编辑的全部直接提及。"
  defdelegate post_edit_mention_evidence(operation, scope, recipient),
    to: __MODULE__.Articles.EditMention,
    as: :topic_evidence

  @doc "由社区所有者管理私有成员实例。"
  defdelegate update_private_membership(site, actor, command_id, params),
    to: __MODULE__.Communities.PrivateMembership,
    as: :execute

  @doc "读取当前成员实例或公开范围。"
  defdelegate private_membership_context(site_id, user_id),
    to: __MODULE__.Communities.PrivateMembers,
    as: :context

  @doc "按稳定社区引用读取当前成员身份。"
  defdelegate private_membership_context_by_ref(ref, user_id),
    to: __MODULE__.Communities.PrivateMembers,
    as: :context_by_ref

  @doc "读取当前私有边界。"
  defdelegate private_membership_boundary(site_id),
    to: __MODULE__.Communities.PrivateMembers,
    as: :boundary

  @doc "在原发生事务中冻结私有边界。"
  defdelegate private_membership_boundary_in_transaction(site_id),
    to: __MODULE__.Communities.PrivateMembers,
    as: :boundary_in_transaction

  @doc "使用原私有边界筛选仍连续的成员。"
  defdelegate private_membership_candidates(site_id, boundary),
    to: __MODULE__.Communities.PrivateMembers,
    as: :candidates

  @doc "核验原发生时有效且连续的成员实例。"
  defdelegate verify_private_membership(site_id, user_id, boundary, member_id),
    to: __MODULE__.Communities.PrivateMembers,
    as: :verify

  @doc "在本人订阅命令内锁定社区并核验当前读权限。"
  defdelegate authorize_community_subscription_in_transaction(actor, community),
    to: __MODULE__.Communities.Subscriptions.Policy,
    as: :authorize

  @doc "锁定原 Post 绑定并核验本人订阅的读权限。"
  defdelegate authorize_post_subscription_in_transaction(article, actor, scope),
    to: __MODULE__.Communities.Subscriptions.Policy,
    as: :authorize_post

  @doc "核验请求社区的当前 Post 绑定和本人读权限。"
  defdelegate post_subscription_scope(article, actor),
    to: __MODULE__.Communities.Subscriptions.Policy,
    as: :post_scope

  @doc "按社区编号定位 Ticket 订阅候选，后续由本人选择命令授权。"
  defdelegate ticket_subscription_article(site, inner_id, actor),
    to: __MODULE__.Tickets.NoticeAuthority,
    as: :subscription_article

  @doc "将本人 Ticket 订阅失败映射为稳定的领域错误。"
  def ticket_subscription_error(:resource_unverified) do
    {:error, __MODULE__.Tickets.ErrorCat.not_found()}
  end

  def ticket_subscription_error(:invalid_subscription_request) do
    {:error, __MODULE__.Tickets.ErrorCat.invalid_ticket_content()}
  end

  def ticket_subscription_error(:stale_subscription) do
    {:error, __MODULE__.Tickets.ErrorCat.version_conflict()}
  end

  def ticket_subscription_error(reason), do: {:error, reason}

  @doc "回执读回时复核原 Post 公开范围及本人权限。"
  defdelegate read_post_subscription_scope(article, actor, scope),
    to: __MODULE__.Communities.Subscriptions.Policy,
    as: :read_post

  @doc "在本人站内读事务内核对两端绑定和当前访问。"
  defdelegate read_reference_subscription_proof(source, recipient),
    to: __MODULE__.Mentions.SubscriptionSource,
    as: :read_proof

  @doc "核对引用两端连续绑定及原实例。"
  defdelegate verify_reference_subscription_in_transaction(event),
    to: __MODULE__.Mentions.SubscriptionSource,
    as: :verify

  @doc "按原封存发布读取当前 Doc 可见性。"
  defdelegate read_doc_subscription_proof(source, match),
    to: __MODULE__.DocTree.Publish.SubscriptionSource,
    as: :read_proof

  @doc "复核封存发布的原文章、选版及连续绑定。"
  defdelegate verify_doc_subscription_in_transaction(source),
    to: __MODULE__.DocTree.Publish.SubscriptionSource,
    as: :verify

  @doc "读取原 Ticket 活动与当前可见性。"
  defdelegate read_ticket_subscription_proof(source, match),
    to: __MODULE__.Tickets.NoticeAuthority,
    as: :subscription_proof

  @doc "在原 Ticket 订阅扫描事务中核对活动与连续绑定。"
  defdelegate verify_ticket_subscription_in_transaction(source),
    to: __MODULE__.Tickets.NoticeAuthority,
    as: :verify_subscription

  @doc "按原资源发生锁定域和原绑定，核对当前公开状态。"
  defdelegate locked_post_resource_subscription(source),
    to: __MODULE__.Comments.ResourceSubscription,
    as: :locked

  @doc "复用原资源的站内发生和授权证据。"
  defdelegate reconcile_post_resource_subscription(fact, match, state, eligibility),
    to: __MODULE__.Comments.ResourceSubscription,
    as: :reconcile

  @doc "在收件人读锁内批量核对原解答范围和当前可见性。"
  defdelegate read_post_solution_proofs(matches),
    to: __MODULE__.Comments.ResourceSolution,
    as: :read_proofs

  @doc "在收件人事务中批量复核顶层评论的原来源和当前连续范围。"
  defdelegate read_post_comment_proofs(matches),
    to: __MODULE__.Comments.ResourceCommentProof,
    as: :read

  @doc "在本人订阅命令中同步社区人数。"
  defdelegate project_community_subscribers_in_transaction(community, count),
    to: __MODULE__.Communities.Subscriptions.Policy,
    as: :project_count

  @doc "检查由调用方事务持有的社区工作流准入。"
  defdelegate authorize_community_workflow_in_transaction(actor, action, community),
    to: GroupherServer.CMS.Gate,
    as: :check_community_workflow_in_transaction

  @doc "锁定指定社区的文章绑定并在通过当前写入准入后运行回调。"
  defdelegate with_article_community_check(actor, action, community, article, callback),
    to: GroupherServer.CMS.Gate,
    as: :with_community_check

  @doc "返回 CMS 文章正文包当前的 Schema 版本。"
  defdelegate article_body_schema_version(),
    to: GroupherServer.CMS.Artiment.BodyBag,
    as: :schema_version

  @doc "Batch-loads reaction metadata for one thread of Gate-scoped Article details."
  defdelegate list_article_preview_meta(thread, article_ids),
    to: GroupherServer.CMS.Articles.Response,
    as: :preview_meta

  @doc "批量读取同一文章类型的列表点赞预览。"
  defdelegate list_article_upvote_previews(thread, article_ids),
    to: GroupherServer.CMS.Interactions.Projection.Query,
    as: :article_upvote_previews

  @doc "Reads one Gate-scoped Article or Comment reaction preview from its projection owner."
  defdelegate reaction_member_preview(article_path, comment_inner_id, type, emotion, viewer),
    to: GroupherServer.CMS.Interactions.Projection.Query,
    as: :member_preview

  @doc "Applies one collect fact and its synchronous projections in the caller-owned transaction."
  @spec apply_collect_change_in_transaction(struct(), struct(), :add | :remove, Ecto.UUID.t()) ::
          {:ok, {struct(), :changed | :unchanged}} | {:error, term()}
  defdelegate apply_collect_change_in_transaction(canonical, actor, operation, command_id),
    to: GroupherServer.CMS.Interactions.Reactions.CollectChange,
    as: :apply

  @doc "Builds an ArticleCollect changeset for an Accounts-owned embedded collection."
  @spec article_collect_changeset(struct(), map()) :: Ecto.Changeset.t()
  def article_collect_changeset(article_collect, attrs) do
    GroupherServer.CMS.Model.ArticleCollect.changeset(article_collect, attrs)
  end

  @doc "Expands the registered CMS Article thread values at compile time."
  defmacro expand_artiment_thread_values do
    GroupherServer.CMS.Artiment.Threads.values()
  end

  @doc """
  Expands the Article list order values accepted by its Query contract.

  ## Examples

      enum(:article_order_enum, do: enum_values(CMS.expand_article_order_values()))
  """
  defmacro expand_article_order_values do
    Macro.escape(GroupherServer.CMS.Articles.Query.Contract.order_values())
  end

  @doc """
  Expands the Article list sort values accepted by its Query contract.

  ## Examples

      CMS.Articles.Query.Contract.sort_values()
      #=> [:most_views, :least_views, :asc_inserted, :desc_inserted, :asc_active, :desc_active]
  """
  defmacro expand_article_sort_values do
    Macro.escape(GroupherServer.CMS.Articles.Query.Contract.sort_values())
  end

  @doc """
  Expands the Community list sort values accepted by its Query contract.

  ## Examples

      CMS.Communities.Query.Contract.sort_values()
      #=> [:desc_inserted, :asc_inserted, :most_views, :least_views]
  """
  defmacro expand_community_sort_values do
    Macro.escape(GroupherServer.CMS.Communities.Query.Contract.sort_values())
  end

  @doc """
  Locks a ReviewBot target in the CMS resource order before the Check row is locked.

  ## Examples

      CMS.review_target_for_update(check.target_key, check.scope_key)
      #=> {:ok, target_context} | {:error, reason}
  """
  @spec review_target_for_update(String.t(), String.t()) :: {:ok, map()} | {:error, term()}
  defdelegate review_target_for_update(target_key, scope_key),
    to: GroupherServer.CMS.Review,
    as: :target_for_update

  @doc "Checks the observed public content version and returns the locked target."
  defdelegate validate_report_target_in_transaction(target),
    to: GroupherServer.CMS.Review

  @doc "Returns the configured count of active reporters required for an automatic hold."
  defdelegate report_threshold(), to: __MODULE__.Review.Config

  @doc "Applies the report threshold restriction from the current locked CMS target."
  defdelegate apply_report_threshold_in_transaction(report, locked_target),
    to: GroupherServer.CMS.Review.Threshold,
    as: :apply_report_in_transaction

  @doc "Returns the closed CMS reviewer decision action set."
  def list_review_decision_actions, do: GroupherServer.CMS.Review.Const.decision_actions()

  @doc "Expands the closed CMS review result action values for GraphQL enum declarations."
  defmacro expand_review_result_action_values do
    Macro.escape(GroupherServer.CMS.Review.Const.result_actions())
  end

  @doc "Returns a safe review status for the author of a CMS target."
  defdelegate review_notice_for_author(target, actor),
    to: GroupherServer.CMS.Review,
    as: :notice_for_author

  @doc "Creates the current scoped review request inside the resource command transaction."
  @spec create_artiment_review_in_transaction(map()) ::
          {:ok, struct()} | {:error, term()}
  defdelegate create_artiment_review_in_transaction(attrs),
    to: GroupherServer.CMS.Review.Requests,
    as: :create_in_transaction

  @doc "Pins one submitted content snapshot to every configured ReviewBot scope."
  @spec register_artiment_reviews_in_transaction(map(), map(), map(), atom()) ::
          {:ok, [struct()]} | {:error, term()}
  defdelegate register_artiment_reviews_in_transaction(target, content, configs, trigger),
    to: GroupherServer.CMS.Review.RequestSubmission,
    as: :register_in_transaction

  @doc "Supersedes one target scope's current CMS requests in its resource transaction."
  @spec supersede_review_scope_in_transaction(map(), Ecto.UUID.t()) ::
          {:ok, :pass} | {:error, term()}
  defdelegate supersede_review_scope_in_transaction(attrs, operation_ref),
    to: GroupherServer.CMS.Review.Requests,
    as: :supersede_scope_in_transaction

  @doc "Locks current request rows for one target scope in the caller's transaction."
  defdelegate current_artiment_reviews_for_scope_in_transaction(attrs),
    to: GroupherServer.CMS.Review.Requests,
    as: :current_for_scope_in_transaction

  @doc "Applies a human review decision to one CMS target scope in the caller transaction."
  defdelegate apply_review_decision_in_transaction(
                target_key,
                scope_key,
                action,
                actor,
                operation_ref
              ),
              to: GroupherServer.CMS.Review.Decisions,
              as: :apply_in_transaction

  @doc "Runs an authorized CMS review decision through its Receipt-backed resource Command."
  defdelegate decide_review_target(target_key, scope_key, action, actor, command_id),
    to: GroupherServer.CMS.Review.Commands.Decide,
    as: :execute

  @doc "Starts a receipt-backed AI recheck for current public content in one scope."
  defdelegate recheck_review_target(target_key, scope_key, actor, command_id),
    to: GroupherServer.CMS.Review.Commands.Recheck,
    as: :execute

  @doc "Returns a request only while its current CMS scope and short-lived payload remain valid."
  @spec current_artiment_review(Ecto.UUID.t()) :: {:ok, struct()} | {:error, term()}
  defdelegate current_artiment_review(request_id),
    to: GroupherServer.CMS.Review.Requests,
    as: :current

  @doc "Returns the current request for one canonical CMS review scope."
  defdelegate current_review_for_scope(attrs),
    to: GroupherServer.CMS.Review.Requests,
    as: :current_for_scope

  @doc "Lists retained checks for one resource and review scope."
  defdelegate list_review_history_for_scope(attrs, limit, offset),
    to: GroupherServer.CMS.Review.Requests,
    as: :history_for_scope

  @doc "Lists current review requests that need a human decision in one scope."
  defdelegate list_pending_artiment_reviews(attrs, limit \\ 50, offset \\ 0),
    to: GroupherServer.CMS.Review.Requests,
    as: :pending_for_scope

  @doc "Expires unprocessed CMS review payloads in a bounded batch."
  defdelegate expire_artiment_review_payloads(batch_size),
    to: GroupherServer.CMS.Review.Requests,
    as: :expire_payloads

  @doc "Claims a current review request before provider work begins."
  @spec claim_artiment_review_in_transaction(Ecto.UUID.t()) ::
          {:ok, struct()} | {:error, term()}
  defdelegate claim_artiment_review_in_transaction(request_id),
    to: GroupherServer.CMS.Review.Requests,
    as: :claim_in_transaction

  @doc "Stores a completed opinion only while the scoped request is still current."
  @spec complete_artiment_review_in_transaction(Ecto.UUID.t(), map()) ::
          {:ok, struct()} | {:error, term()}
  defdelegate complete_artiment_review_in_transaction(request_id, result),
    to: GroupherServer.CMS.Review.Requests,
    as: :complete_in_transaction

  @doc "Stores terminal provider failure and clears the request payload."
  @spec fail_artiment_review_in_transaction(Ecto.UUID.t(), map()) ::
          {:ok, struct()} | {:error, term()}
  defdelegate fail_artiment_review_in_transaction(request_id, failure),
    to: GroupherServer.CMS.Review.Requests,
    as: :fail_in_transaction

  @doc "Marks a completed current request applied after its resource effects commit."
  @spec mark_artiment_review_applied_in_transaction(Ecto.UUID.t()) ::
          {:ok, struct()} | {:error, term()}
  defdelegate mark_artiment_review_applied_in_transaction(request_id),
    to: GroupherServer.CMS.Review.Requests,
    as: :mark_applied_in_transaction

  @doc "Adds the shared report-count projection through the CMS interaction boundary."
  @spec add_report_projection(struct(), struct()) :: {:ok, term()} | {:error, term()}
  defdelegate add_report_projection(resource, actor),
    to: GroupherServer.CMS.Interactions.Projection,
    as: :add_report

  @doc "Removes the shared report-count projection through the CMS interaction boundary."
  @spec remove_report_projection(struct(), struct()) :: {:ok, term()} | {:error, term()}
  defdelegate remove_report_projection(resource, actor),
    to: GroupherServer.CMS.Interactions.Projection,
    as: :remove_report

  @doc "Returns the standard unavailable-command-result error."
  @spec command_result_unavailable() :: struct()
  defdelegate command_result_unavailable(),
    to: ErrorCat

  @doc "Signs a short-lived asset capability for an approved internal provider read."
  @spec asset_capability_sign(map()) :: {:ok, String.t()} | {:error, term()}
  defdelegate asset_capability_sign(payload), to: GroupherServer.CMS.Assets.Capability, as: :sign

  @doc "Returns the configured Assets Hub public endpoint."
  @spec asset_capability_public_endpoint() :: String.t()
  defdelegate asset_capability_public_endpoint(),
    to: GroupherServer.CMS.Assets.Capability,
    as: :public_endpoint

  @doc """
  Returns active restrictions under the caller's locked Lifecycle transaction.

  ## Examples

      CMS.active_review_blocks(lifecycle, "community:12")
      #=> {:ok, restrictions} | {:error, reason}
  """
  @spec active_review_blocks(struct(), String.t()) :: {:ok, [struct()]} | {:error, term()}
  defdelegate active_review_blocks(lifecycle, scope_key),
    to: GroupherServer.CMS.ReviewBlocks,
    as: :active_for

  @doc "Links the CMS suspicion fact to its Wall item in the current resource transaction."
  defdelegate link_review_item_in_transaction(artiment_review_id, item_id),
    to: GroupherServer.CMS.ReviewBlocks,
    as: :link_item_for_artiment_review_in_transaction

  @doc "Returns the invalid CMS review restriction error."
  defdelegate invalid_review_block_error(), to: ErrorCat, as: :invalid_review_block

  @doc """
  Applies one review restriction through the resource Lifecycle owner.

  ## Examples

      CMS.apply_review_block(locked_lifecycle, attrs)
      #=> {:ok, restriction} | {:error, reason}
  """
  @spec apply_review_block(struct(), map()) :: {:ok, struct()} | {:error, term()}
  def apply_review_block(%GroupherServer.CMS.Model.ArticleLifecycle{} = lifecycle, attrs) do
    GroupherServer.CMS.Articles.Lifecycle.apply_review_block(lifecycle, attrs)
  end

  def apply_review_block(%GroupherServer.CMS.Model.CommentLifecycle{} = lifecycle, attrs) do
    GroupherServer.CMS.Comments.Lifecycle.apply_review_block(lifecycle, attrs)
  end

  def apply_review_block(_lifecycle, _attrs) do
    {:error, ErrorCat.invalid_review_block()}
  end

  @doc """
  Ends selected review restrictions through the resource Lifecycle owner.

  ## Examples

      CMS.end_review_blocks(lifecycle, scope, ids, operation_ref, reason)
      #=> {:ok, :pass} | {:error, reason}
  """
  @spec end_review_blocks(struct(), String.t(), [integer()], Ecto.UUID.t(), String.t()) ::
          {:ok, :pass} | {:error, term()}
  def end_review_blocks(lifecycle, scope_key, ids, operation_ref, reason) do
    case lifecycle do
      %GroupherServer.CMS.Model.ArticleLifecycle{} = article_lifecycle ->
        GroupherServer.CMS.Articles.Lifecycle.end_review_blocks(
          article_lifecycle,
          scope_key,
          ids,
          operation_ref,
          reason
        )

      %GroupherServer.CMS.Model.CommentLifecycle{} = comment_lifecycle ->
        GroupherServer.CMS.Comments.Lifecycle.end_review_blocks(
          comment_lifecycle,
          scope_key,
          ids,
          operation_ref,
          reason
        )

      _ ->
        {:error, ErrorCat.invalid_review_block()}
    end
  end

  @doc """
  Expands the Comment page sort values accepted by its Query contract.

  ## Examples

      CMS.Comments.Query.Contract.sort_values()
      #=> [:asc_inserted, :desc_inserted]
  """
  defmacro expand_comment_sort_values do
    Macro.escape(GroupherServer.CMS.Comments.Query.Contract.sort_values())
  end

  @doc "Expands the Artiment category values at compile time."
  defmacro expand_artiment_category_values do
    GroupherServer.CMS.Artiment.Const.cat_values_ast()
  end

  @doc "Expands the Artiment status values at compile time."
  defmacro expand_artiment_status_values do
    GroupherServer.CMS.Artiment.Const.status_values_ast()
  end

  @doc "Expands the Dashboard Kanban board values at compile time."
  defmacro expand_dashboard_kanban_board_values do
    GroupherServer.CMS.Dashboard.KanbanBoards.values()
  end

  @doc "Returns the CMS Dataloader source used by the GraphQL adapter."
  @spec dataloader_source() :: Dataloader.Ecto.t()
  defdelegate dataloader_source(), to: Query

  @doc "Parses a public Article path into the canonical CMS input shape."
  @spec parse_article_path(map(), keyword()) :: {:ok, ArticlePath.t()} | {:error, term()}
  defdelegate parse_article_path(article_path, opts \\ []), to: ArticlePath, as: :parse

  @doc "Parses the Article path embedded in resolver or middleware arguments."
  @spec parse_article_arguments(map(), keyword()) :: {:ok, map()} | {:error, term()}
  defdelegate parse_article_arguments(arguments, opts \\ []),
    to: ArticlePath,
    as: :parse_arguments

  @doc "Formats internal emotion state for the public API."
  @spec format_emotions(map() | nil, :article | :comment | nil) :: [map()]
  defdelegate format_emotions(emotions, type), to: EmotionFormatter, as: :format

  @doc "Returns public reaction totals without viewer-specific fields."
  @spec emotion_counts(map() | nil, :article | :comment | nil) :: [map()]
  defdelegate emotion_counts(emotions, type), to: EmotionFormatter, as: :counts

  @doc "Returns the CMS Article type used by the Analysis projection."
  @spec article_insights_type(map()) :: {:ok, atom()} | {:error, term()}
  defdelegate article_insights_type(article), to: Insights, as: :article_type

  @doc "Authorizes an already loaded Article for Insights reads."
  @spec authorize_article_insights(map(), term(), atom(), keyword()) ::
          {:ok, :pass} | {:error, term()}
  defdelegate authorize_article_insights(article, viewer, article_type, opts),
    to: Insights,
    as: :authorize

  @doc "Resolves and authorizes a public Article path for an Insights read."
  @spec resolve_insights_binding(map(), term(), keyword()) ::
          {:ok, {map(), integer()}} | {:error, term()}
  defdelegate resolve_insights_binding(article_path, viewer, opts),
    to: Insights,
    as: :resolve_with_binding

  @doc "Resolves the authorized article at its current community path."
  @spec resolve_article_for_insights(map(), term(), keyword()) :: {:ok, map()} | {:error, term()}
  defdelegate resolve_article_for_insights(article_path, viewer, opts),
    to: Insights,
    as: :resolve

  @doc "在管理事务内复核定向工作的受控操作者。"
  defdelegate authorize_directed_management(owner, action, principal),
    to: __MODULE__.Outbox.DirectedAuthority,
    as: :authorize

  @doc "在调用方事务中查询原领域的脱敏失败状态。"
  defdelegate directed_recovery_state(owner, event_id, principal),
    to: __MODULE__.Outbox.Recovery,
    as: :directed_state

  @doc "隔离管理入口只重投可确认的失败代次，冻结结果保留原尝试。"
  defdelegate retry_directed_event(request, principal),
    to: __MODULE__.Outbox.Recovery,
    as: :retry_directed

  @doc "Delivers one committed CMS outbox event through its owning workflow."
  @spec deliver_outbox(atom(), Oban.Job.t()) :: Oban.Worker.result()
  def deliver_outbox(type, job), do: GroupherServer.CMS.Outbox.Workflow.perform(type, job)

  @doc """
  Diagnoses failed effects from immutable publication facts without resetting them.

  ## Examples

      CMS.diagnose_outbox_failures(root_user, 50)
      #=> {:ok, %{scanned: 0, pending: [], superseded: []}}
  """
  def diagnose_outbox_failures(actor, limit \\ 50) do
    GroupherServer.CMS.Outbox.diagnose_failures(actor, limit)
  end

  @doc "按配置的恢复窗口清理已经完成交付的互动载荷。"
  defdelegate prune_interaction_sources(now, limit),
    to: GroupherServer.CMS.Outbox.InteractionRetention,
    as: :prune

  @doc "经当前系统管理员授权，定向重新开放失败的互动待办或合并进度。"
  defdelegate retry_interaction_work(kind, id, expected_generation, actor, reason),
    to: GroupherServer.CMS.Outbox.InteractionRecovery,
    as: :retry

  @doc "Retries one dead Outbox event after checking the current system-root Passport."
  @spec retry_outbox_event(
          Ecto.UUID.t(),
          pos_integer(),
          GroupherServer.Accounts.Model.User.t(),
          String.t()
        ) ::
          {:ok, map()} | {:error, term()}
  def retry_outbox_event(event_id, expected_failure_generation, actor, reason) do
    GroupherServer.CMS.Outbox.retry_event(
      event_id,
      expected_failure_generation,
      actor,
      reason
    )
  end

  @doc "Executes a typed Article effect through the public CMS boundary."
  @spec articles_effect(map()) :: {:ok, term()} | {:error, term()}
  defdelegate articles_effect(effect), to: GroupherServer.CMS.Articles.Effects, as: :run

  @doc "Resolves the canonical ArticleBinding for an Article and Community reference."
  @spec resolve_article_binding(term(), term()) ::
          {:ok, GroupherServer.CMS.Model.ArticleBinding.t()} | {:error, term()}
  defdelegate resolve_article_binding(article_ref, community_ref),
    to: GroupherServer.CMS.FrontDesk,
    as: :resolve_binding

  @doc "Delegates GroupherServer.CMS.ArticleStats.for_article/2 through the CMS Context boundary."
  defdelegate article_stats_for_article(arg1, arg2),
    to: GroupherServer.CMS.ArticleStats,
    as: :for_article

  @doc "Delegates GroupherServer.CMS.ArticleStats.read_public/3 through the CMS Context boundary."
  defdelegate public_article_stats(arg1, arg2, arg3),
    to: GroupherServer.CMS.ArticleStats,
    as: :read_public

  @doc "Delegates GroupherServer.CMS.Articles.Bindings.all/1 through the CMS Context boundary."
  defdelegate articles_bindings_all(arg1), to: GroupherServer.CMS.Articles.Bindings, as: :all

  @doc "按当前读取者的社区和文章访问范围批量取统计。"
  defdelegate article_stats_for_viewer(community, thread, inner_ids, viewer),
    to: GroupherServer.CMS.ArticleStats,
    as: :read_for_viewer

  @doc "Reads one binding by stable Article and Community identities."
  defdelegate article_binding(article_id, community_id),
    to: GroupherServer.CMS.Articles.Bindings,
    as: :fetch_binding

  @doc "Delegates GroupherServer.CMS.Articles.Bindings.get/2 through the CMS Context boundary."
  defdelegate articles_bindings_get(arg1, arg2),
    to: GroupherServer.CMS.Articles.Bindings,
    as: :get

  @doc "Delegates GroupherServer.CMS.Articles.Bindings.Tags.list/1 through the CMS Context boundary."
  defdelegate articles_bindings_tags_list(arg1),
    to: GroupherServer.CMS.Articles.Bindings.Tags,
    as: :list

  @doc "Delegates GroupherServer.CMS.Articles.count_published/2 through the CMS Context boundary."
  defdelegate articles_count_published(arg1, arg2),
    to: GroupherServer.CMS.Articles,
    as: :count_published

  @doc "Delegates GroupherServer.CMS.Articles.cover_edit_info/2 through the CMS Context boundary."
  defdelegate article_cover_edit_info(arg1, arg2),
    to: GroupherServer.CMS.Articles,
    as: :cover_edit_info

  @doc "Delegates stable Article WorkingCopy creation through the CMS boundary."
  defdelegate create_article(arg1, arg2, arg3, arg4, arg5),
    to: GroupherServer.CMS.Articles,
    as: :create_article

  @doc "Delegates one-transaction Article creation and first publication through CMS."
  defdelegate create_and_publish_article(arg1, arg2, arg3, arg4, arg5),
    to: GroupherServer.CMS.Articles,
    as: :create_and_publish_article

  @doc "Delegates Article WorkingCopy save through the CMS boundary."
  defdelegate save_article_working_copy(arg1, arg2, arg3, arg4, arg5, arg6, arg7),
    to: GroupherServer.CMS.Articles,
    as: :save_working_copy

  @doc "Delegates a WorkingCopy save with trusted history provenance."
  defdelegate save_article_working_copy(arg1, arg2, arg3, arg4, arg5, arg6, arg7, arg8),
    to: GroupherServer.CMS.Articles,
    as: :save_working_copy

  @doc "Delegates Snapshot-based WorkingCopy creation through the CMS boundary."
  defdelegate fork_article_snapshot(arg1, arg2, arg3, arg4, arg5, arg6),
    to: GroupherServer.CMS.Articles,
    as: :fork_snapshot

  @doc "Delegates Snapshot fork with trusted history provenance."
  defdelegate fork_article_snapshot(arg1, arg2, arg3, arg4, arg5, arg6, arg7),
    to: GroupherServer.CMS.Articles,
    as: :fork_snapshot

  @doc "Lists editable WorkingCopies for one Article through the CMS boundary."
  defdelegate list_article_working_copies(arg1, arg2),
    to: GroupherServer.CMS.Articles,
    as: :working_copies

  @doc "Lists immutable Snapshots for one Article through the CMS boundary."
  defdelegate list_article_snapshots(arg1, arg2),
    to: GroupherServer.CMS.Articles,
    as: :snapshots

  @doc "Loads one immutable Article Snapshot through the CMS boundary."
  defdelegate articles_snapshot(arg1, arg2, arg3),
    to: GroupherServer.CMS.Articles,
    as: :snapshot

  @doc "Reads an Article event page through its history permission boundary."
  defdelegate page_article_history_events(article_id, actor, opts),
    to: GroupherServer.CMS.Articles,
    as: :history_events

  @doc "Finds the caller's authorized Article creation for a command identity."
  defdelegate find_article_creation_by_command(command_id, community_id, actor),
    to: GroupherServer.CMS.Articles,
    as: :find_creation_by_command

  @doc "Verifies an authorized Article creation and optional publication."
  defdelegate verify_post_creation(input, actor),
    to: GroupherServer.CMS.Articles,
    as: :verify_creation

  @doc "Reads one Article history event through its history permission boundary."
  defdelegate article_history_event(article_id, event_id, actor, opts),
    to: GroupherServer.CMS.Articles,
    as: :history_event

  @doc "Compares explicit Article versions through its history permission boundary."
  defdelegate diff_article_versions(article_id, before, after_version, actor),
    to: GroupherServer.CMS.Articles,
    as: :history_diff

  @doc "Checks Article WorkingCopy admission through the owner capability."
  defdelegate check_article_working_copy_access(actor, action, article, community),
    to: GroupherServer.CMS.Articles.WorkingCopy,
    as: :access_check

  @doc "Returns the typed fields owned by one WorkingCopy."
  defdelegate working_copy_thread_fields(working_copy),
    to: GroupherServer.CMS.Articles.WorkingCopy,
    as: :working_copy_thread_fields

  @doc "Returns the tag IDs owned by one Article WorkingCopy."
  defdelegate list_working_copy_tag_ids(working_copy),
    to: GroupherServer.CMS.Articles.WorkingCopy,
    as: :working_copy_tag_ids

  @doc "Returns the typed fields fixed into one Article Snapshot."
  defdelegate snapshot_thread_fields(snapshot),
    to: GroupherServer.CMS.Articles.WorkingCopy,
    as: :snapshot_thread_fields

  @doc "Reads the complete body of an authorized Article content owner."
  defdelegate article_body_document(owner),
    to: GroupherServer.CMS.Articles.Body,
    as: :document

  @doc "Returns the tag IDs captured by one Article Snapshot."
  defdelegate list_snapshot_tag_ids(snapshot),
    to: GroupherServer.CMS.Articles.WorkingCopy,
    as: :snapshot_tag_ids

  @doc "Delegates GroupherServer.CMS.Articles.trashed_article/4 through the CMS Context boundary."
  defdelegate trashed_article(arg1, arg2, arg3, actor),
    to: GroupherServer.CMS.Articles,
    as: :trashed_article

  @doc "Pages current Trash memberships through the CMS Context boundary."
  defdelegate page_trashed_articles(community, filter, pagi, actor),
    to: GroupherServer.CMS.Articles,
    as: :list_trashed

  @doc "Delegates GroupherServer.CMS.Articles.lock_comments_result/2 through the CMS Context boundary."
  defdelegate lock_article_comments(arg1, arg2),
    to: GroupherServer.CMS.Articles,
    as: :lock_comments_result

  @doc "Delegates GroupherServer.CMS.Articles.lock_comments_result/3 through the CMS Context boundary."
  defdelegate lock_article_comments(arg1, arg2, arg3),
    to: GroupherServer.CMS.Articles,
    as: :lock_comments_result

  @doc "Delegates GroupherServer.CMS.Articles.mirror/6 through the CMS Context boundary."
  defdelegate mirror_article(arg1, arg2, arg3, arg4, arg5, arg6),
    to: GroupherServer.CMS.Articles,
    as: :mirror

  @doc "Delegates GroupherServer.CMS.Articles.move/6 through the CMS Context boundary."
  defdelegate move_article(arg1, arg2, arg3, arg4, arg5, arg6),
    to: GroupherServer.CMS.Articles,
    as: :move

  @doc "Pages canonical ArticleLite collections through the CMS Context boundary."
  defdelegate page_articles(thread, filter, pagi), to: GroupherServer.CMS.Articles, as: :page

  @doc "Pages filtered Articles in a thread and presents entries for the given viewer."
  defdelegate page_articles(thread, filter, pagi, viewer),
    to: GroupherServer.CMS.Articles,
    as: :page

  @doc "Pages Articles for the viewer with explicit pagination and pinned-entry options."
  defdelegate page_articles(thread, filter, pagi, viewer, opts),
    to: GroupherServer.CMS.Articles,
    as: :page

  @doc "Adds or removes a Ticket dependency using the successor workflow version."
  defdelegate set_ticket_dependency(
                community,
                ticket_id,
                attrs,
                expected_version,
                actor,
                command_id
              ), to: GroupherServer.CMS.Tickets, as: :set_dependency

  @doc "Refreshes the published feedback previews containing an updated public account."
  defdelegate refresh_ticket_feedback_profile(user),
    to: GroupherServer.CMS.Tickets.InteractionIntents,
    as: :profile_changed

  @doc "Reconciles a committed batch of public Ticket feedback changes."
  defdelegate consume_ticket_feedback(community_id, change_id, context),
    to: GroupherServer.CMS.Tickets.InteractionIntents,
    as: :consume

  @doc "执行 Ticket 反馈任务及其可靠失败处理。"
  defdelegate deliver_ticket_feedback(job),
    to: GroupherServer.CMS.Tickets.FeedbackDelivery,
    as: :deliver

  @doc "Marks a feedback projection unavailable after the last job attempt."
  defdelegate mark_ticket_feedback_failed(change_id),
    to: GroupherServer.CMS.Tickets.InteractionIntents,
    as: :failed

  @doc "Returns the public Ticket board counts and unique participants."
  defdelegate ticket_board_feedback(community),
    to: GroupherServer.CMS.Tickets,
    as: :board_feedback

  @doc "Batches public source totals and participants for the selected Tickets."
  defdelegate list_ticket_feedback_summaries(community, ids),
    to: GroupherServer.CMS.Tickets,
    as: :feedback_summaries

  @doc "Pages visible feedback sources, participants and their scoped relations."
  defdelegate page_ticket_feedback(type, community, args, actor \\ nil),
    to: GroupherServer.CMS.Tickets,
    as: :feedback_page

  @doc "校验建单时显式传入的标题和摘要。"
  defdelegate validate_ticket_creation(attrs), to: __MODULE__.Tickets, as: :validate_creation

  @doc "返回建单标题与摘要的 UTF-8 字节限制。"
  defdelegate ticket_creation_limits(), to: __MODULE__.Tickets, as: :creation_limits

  @doc "返回工单进度更新正文的字节上限。"
  defdelegate ticket_update_body_limit(), to: __MODULE__.Model.TicketUpdate, as: :body_limit

  @doc "按收据的 UUID 语义核验命令标识。"
  defdelegate validate_command_id(value), to: __MODULE__.Command.Receipt

  @doc "Returns the static page size for Ticket offset reads."
  defdelegate ticket_default_page_size(),
    to: GroupherServer.CMS.Tickets,
    as: :default_page_size

  @doc "Pages public Ticket Timeline rows by overlapping plan dates."
  defdelegate page_ticket_timeline(community, args), to: GroupherServer.CMS.Tickets, as: :timeline

  @doc "Lists visible scheduling dependencies for an internal Ticket."
  defdelegate list_ticket_dependencies(community, id, actor),
    to: GroupherServer.CMS.Tickets,
    as: :dependencies

  @doc "Pages public User Tickets through the dedicated Ticket query boundary."
  defdelegate page_public_tickets(community, filter, pagi),
    to: GroupherServer.CMS.Tickets,
    as: :page_public

  @doc "Pages internal User Tickets after Ticket Gate admission."
  defdelegate page_internal_tickets(community, actor, filter, pagi),
    to: GroupherServer.CMS.Tickets,
    as: :page_internal

  @doc "Loads a public User Ticket by its Community-shared number."
  defdelegate public_ticket(community, inner_id, viewer \\ nil),
    to: GroupherServer.CMS.Tickets,
    as: :public_ticket

  @doc "Loads an internal Ticket after Ticket Gate admission."
  defdelegate internal_ticket(community, ticket_id, actor),
    to: GroupherServer.CMS.Tickets,
    as: :internal_ticket

  @doc "Verifies an internal Ticket target through its current Community Gate without loading detail."
  defdelegate internal_ticket_ref(community, ticket_id, actor),
    to: GroupherServer.CMS.Tickets.Query,
    as: :internal_ref

  @doc "Pages internal Ticket Activity through the Ticket Gate."
  defdelegate page_internal_ticket_activity(community, ticket_id, actor, pagi \\ nil),
    to: GroupherServer.CMS.Tickets,
    as: :activity_internal

  @doc "Builds public Ticket columns for the Community Kanban."
  defdelegate list_grouped_public_tickets(community, pagi),
    to: GroupherServer.CMS.Tickets,
    as: :grouped_public

  @doc "Builds internal Ticket columns after Ticket Gate admission."
  defdelegate list_grouped_internal_tickets(community, actor, pagi),
    to: GroupherServer.CMS.Tickets,
    as: :grouped_internal

  @doc "Applies the board filter and pagination separately to the actor's todo, wip and done Ticket columns."
  defdelegate list_grouped_internal_tickets(community, actor, pagi, filter),
    to: GroupherServer.CMS.Tickets,
    as: :grouped_internal

  @doc "Searches internal Ticket titles through the Ticket-only PostgreSQL query."
  defdelegate search_internal_tickets(community, query, actor, pagi),
    to: GroupherServer.CMS.Tickets,
    as: :search_internal

  @doc "Searches internal Tickets by title and optional type."
  defdelegate search_internal_tickets(community, query, actor, pagi, type),
    to: GroupherServer.CMS.Tickets,
    as: :search_internal

  @doc "Computes current public User Ticket progress for a batch of Post ids."
  defdelegate post_ticket_progress(community, post_ids, viewer \\ nil),
    to: GroupherServer.CMS.Tickets,
    as: :post_progress

  @doc "Projects readable public Ticket targets for Article Activity in one Community."
  defdelegate tickets_public_activity_targets(community, ticket_ids),
    to: GroupherServer.CMS.Tickets,
    as: :public_activity_targets

  @doc "Returns all internally readable User Tickets linked to one Post."
  defdelegate list_internal_tickets_linked_to_post(community, post_id, actor),
    to: GroupherServer.CMS.Tickets,
    as: :linked_to_post_internal

  @doc "Creates a public User Ticket from one public Post."
  defdelegate create_ticket_from_post(community, post_id, attrs, actor, command_id),
    to: GroupherServer.CMS.Tickets,
    as: :create_from_post

  @doc "Creates a private Worker Ticket under a User Ticket."
  defdelegate create_ticket_worker(
                community,
                parent_id,
                attrs,
                expected_version,
                actor,
                command_id
              ),
              to: GroupherServer.CMS.Tickets,
              as: :create_worker

  @doc "Creates an internal Case Ticket."
  defdelegate create_ticket_case(community, attrs, actor, command_id),
    to: GroupherServer.CMS.Tickets,
    as: :create_case

  @doc "Adds a User Ticket to a Case."
  defdelegate add_ticket_case_member(
                community,
                case_id,
                ticket_id,
                expected_version,
                actor,
                command_id
              ),
              to: GroupherServer.CMS.Tickets,
              as: :add_case_member

  @doc "Removes a User Ticket from a Case."
  defdelegate remove_ticket_case_member(
                community,
                case_id,
                ticket_id,
                expected_version,
                actor,
                command_id
              ),
              to: GroupherServer.CMS.Tickets,
              as: :remove_case_member

  @doc "Links a Worker as a Case's shared fix."
  defdelegate add_ticket_case_worker(
                community,
                case_id,
                worker_id,
                expected_version,
                actor,
                command_id
              ),
              to: GroupherServer.CMS.Tickets,
              as: :add_case_worker

  @doc "Replaces the users assigned to a Ticket."
  defdelegate set_ticket_assignees(
                community,
                ticket_id,
                user_logins,
                expected_version,
                actor,
                command_id
              ),
              to: GroupherServer.CMS.Tickets,
              as: :set_assignees

  @doc "Replaces internal Post tags assigned to a Ticket."
  defdelegate set_ticket_tags(
                community,
                ticket_id,
                tag_ids,
                expected_version,
                actor,
                command_id
              ),
              to: GroupherServer.CMS.Tickets,
              as: :set_tags

  @doc "Replaces normalized internal Ticket facets."
  defdelegate set_ticket_facets(
                community,
                ticket_id,
                facets,
                expected_version,
                actor,
                command_id
              ),
              to: GroupherServer.CMS.Tickets,
              as: :set_facets

  @doc "Applies a versioned Ticket work-state transition."
  defdelegate transition_ticket(
                community,
                ticket_id,
                status,
                expected_version,
                actor,
                command_id
              ),
              to: GroupherServer.CMS.Tickets,
              as: :transition

  @doc "Moves a Ticket within or between work columns."
  defdelegate move_ticket(
                community,
                ticket_id,
                status,
                rank,
                expected_version,
                actor,
                command_id
              ),
              to: GroupherServer.CMS.Tickets,
              as: :move_ticket

  @doc "Updates Ticket content, priority and planned dates."
  defdelegate update_ticket(community, ticket_id, attrs, expected_version, actor, command_id),
    to: GroupherServer.CMS.Tickets,
    as: :update_ticket

  @doc "Ensures a Ticket Article Draft workspace."
  defdelegate ensure_ticket_draft(community, ticket_id, lifecycle_version, actor, command_id),
    to: GroupherServer.CMS.Tickets,
    as: :ensure_draft

  @doc "Saves a Ticket Article Draft with Draft and Lifecycle versions."
  defdelegate save_ticket_draft(
                community,
                ticket_id,
                attrs,
                draft_version,
                lifecycle_version,
                actor,
                command_id
              ),
              to: GroupherServer.CMS.Tickets,
              as: :save_draft

  @doc "Publishes a Ticket Draft with all three concurrency versions."
  defdelegate publish_ticket(
                community,
                ticket_id,
                reason,
                draft_version,
                lifecycle_version,
                workflow_version,
                actor,
                command_id,
                expected_preview
              ),
              to: GroupherServer.CMS.Tickets,
              as: :publish

  @doc "Moves a Ticket to Article Draft state."
  defdelegate move_ticket_to_draft(
                community,
                ticket_id,
                reason,
                lifecycle_version,
                actor,
                command_id
              ),
              to: GroupherServer.CMS.Tickets,
              as: :move_to_draft

  @doc "Appends an internal or public Ticket progress update."
  defdelegate add_ticket_update(
                community,
                ticket_id,
                body,
                visibility,
                expected_version,
                actor,
                command_id
              ),
              to: GroupherServer.CMS.Tickets,
              as: :add_update

  @doc "Appends a Ticket update that may correct a prior public update."
  defdelegate add_ticket_update(
                community,
                ticket_id,
                body,
                visibility,
                supersedes_id,
                lifecycle_version,
                workflow_version,
                actor,
                command_id
              ),
              to: GroupherServer.CMS.Tickets,
              as: :add_update

  @doc "Appends a Ticket update that may correct a prior public update."
  defdelegate add_ticket_update(
                community,
                ticket_id,
                body,
                visibility,
                supersedes_id,
                expected_version,
                actor,
                command_id
              ),
              to: GroupherServer.CMS.Tickets,
              as: :add_update

  @doc "Links a typed source to a User Ticket."
  defdelegate link_ticket_source(
                community,
                ticket_id,
                type,
                source_id,
                expected_version,
                actor,
                command_id
              ),
              to: GroupherServer.CMS.Tickets,
              as: :link_source

  @doc "Unlinks a source relation by its TicketSource identity."
  defdelegate unlink_ticket_source(
                community,
                ticket_id,
                source_id,
                expected_version,
                actor,
                command_id
              ),
              to: GroupherServer.CMS.Tickets,
              as: :unlink_source

  @doc "Delegates the bounded ArticleLite path batch through the CMS Context boundary."
  defdelegate articles_lite_paths(arg1),
    to: GroupherServer.CMS.Articles,
    as: :lite_paths

  @doc "Returns canonical public Article binding identities for collection queries."
  defdelegate articles_public_binding_ids(),
    to: GroupherServer.CMS.Articles,
    as: :public_binding_ids

  @doc "Delegates GroupherServer.CMS.Articles.paged_published/4 through the CMS Context boundary."
  defdelegate page_published_articles(arg1, arg2, arg3, arg4),
    to: GroupherServer.CMS.Articles,
    as: :paged_published

  @doc "Delegates GroupherServer.CMS.Articles.paged_published/5 through the CMS Context boundary."
  defdelegate page_published_articles(arg1, arg2, arg3, arg4, arg5),
    to: GroupherServer.CMS.Articles,
    as: :paged_published

  @doc "Delegates GroupherServer.CMS.Articles.permanently_delete_trashed/2 through the CMS Context boundary."
  defdelegate articles_permanently_delete_trashed(arg1, arg2),
    to: GroupherServer.CMS.Articles,
    as: :permanently_delete_trashed

  @doc "Delegates GroupherServer.CMS.Articles.permanently_delete_trashed/3 through the CMS Context boundary."
  defdelegate articles_permanently_delete_trashed(arg1, arg2, arg3),
    to: GroupherServer.CMS.Articles,
    as: :permanently_delete_trashed

  @doc "Permanently deletes a trashed Article by trash item ID through the retry-safe command pipeline."
  defdelegate permanently_delete_trashed_article_with_receipt(arg1, arg2, arg3),
    to: GroupherServer.CMS.Articles,
    as: :permanently_delete_trashed_receipt

  @doc "Delegates GroupherServer.CMS.Articles.pin/4 through the CMS Context boundary."
  defdelegate pin_article(arg1, arg2, arg3, arg4), to: GroupherServer.CMS.Articles, as: :pin

  @doc "Delegates Snapshot-based Article publication through the CMS boundary."
  defdelegate publish_article(arg1, arg2, arg3, arg4, arg5, arg6),
    to: GroupherServer.CMS.Articles,
    as: :publish_article

  @doc "Delegates Article publication with trusted history provenance."
  defdelegate publish_article(arg1, arg2, arg3, arg4, arg5, arg6, arg7),
    to: GroupherServer.CMS.Articles,
    as: :publish_article

  @doc "Delegates deletion of one Article WorkingCopy through CMS."
  defdelegate delete_article_working_copy(arg1, arg2, arg3, arg4, arg5),
    to: GroupherServer.CMS.Articles,
    as: :delete_working_copy

  @doc "Delegates GroupherServer.CMS.Articles.restore_trashed/2 through the CMS Context boundary."
  defdelegate articles_restore_trashed(arg1, arg2),
    to: GroupherServer.CMS.Articles,
    as: :restore_trashed

  @doc "Delegates GroupherServer.CMS.Articles.restore_trashed/3 through the CMS Context boundary."
  defdelegate articles_restore_trashed(arg1, arg2, arg3),
    to: GroupherServer.CMS.Articles,
    as: :restore_trashed

  @doc "Restores an Article by trash item ID through the retry-safe command pipeline."
  defdelegate restore_trashed_article_with_receipt(arg1, arg2, arg3),
    to: GroupherServer.CMS.Articles,
    as: :restore_trashed_receipt

  @doc "Delegates GroupherServer.CMS.Articles.set_cat_result/3 through the CMS Context boundary."
  defdelegate set_article_category(arg1, arg2, arg3),
    to: GroupherServer.CMS.Articles,
    as: :set_cat_result

  @doc "Delegates GroupherServer.CMS.Articles.set_cat_result/4 through the CMS Context boundary."
  defdelegate set_article_category(arg1, arg2, arg3, arg4),
    to: GroupherServer.CMS.Articles,
    as: :set_cat_result

  @doc "Delegates GroupherServer.CMS.Articles.sink_result/2 through the CMS Context boundary."
  defdelegate sink_article(arg1, arg2), to: GroupherServer.CMS.Articles, as: :sink_result

  @doc "Delegates GroupherServer.CMS.Articles.sink_result/3 through the CMS Context boundary."
  defdelegate sink_article(arg1, arg2, arg3),
    to: GroupherServer.CMS.Articles,
    as: :sink_result

  @doc "Delegates GroupherServer.CMS.Articles.trash/2 through the CMS Context boundary."
  defdelegate articles_trash(arg1, arg2), to: GroupherServer.CMS.Articles, as: :trash

  @doc "Delegates GroupherServer.CMS.Articles.trash/3 through the CMS Context boundary."
  defdelegate articles_trash(arg1, arg2, arg3), to: GroupherServer.CMS.Articles, as: :trash

  @doc "Moves an Article to Trash through the retry-safe command pipeline."
  defdelegate trash_article_with_receipt(arg1, arg2, arg3),
    to: GroupherServer.CMS.Articles,
    as: :trash_receipt

  @doc "Delegates GroupherServer.CMS.Articles.undo_lock_comments_result/2 through the CMS Context boundary."
  defdelegate unlock_article_comments(arg1, arg2),
    to: GroupherServer.CMS.Articles,
    as: :undo_lock_comments_result

  @doc "Delegates GroupherServer.CMS.Articles.undo_lock_comments_result/3 through the CMS Context boundary."
  defdelegate unlock_article_comments(arg1, arg2, arg3),
    to: GroupherServer.CMS.Articles,
    as: :undo_lock_comments_result

  @doc "Delegates GroupherServer.CMS.Articles.undo_pin/4 through the CMS Context boundary."
  defdelegate unpin_article(arg1, arg2, arg3, arg4),
    to: GroupherServer.CMS.Articles,
    as: :undo_pin

  @doc "Delegates GroupherServer.CMS.Articles.undo_sink_result/2 through the CMS Context boundary."
  defdelegate unsink_article(arg1, arg2),
    to: GroupherServer.CMS.Articles,
    as: :undo_sink_result

  @doc "Delegates GroupherServer.CMS.Articles.undo_sink_result/3 through the CMS Context boundary."
  defdelegate unsink_article(arg1, arg2, arg3),
    to: GroupherServer.CMS.Articles,
    as: :undo_sink_result

  @doc "Delegates GroupherServer.CMS.Articles.unmirror/4 through the CMS Context boundary."
  defdelegate unmirror_article(arg1, arg2, arg3, arg4),
    to: GroupherServer.CMS.Articles,
    as: :unmirror

  @doc "Delegates GroupherServer.CMS.Artiment.Config.comment_emotions/0 through the CMS Context boundary."
  defdelegate list_configured_comment_emotions(),
    to: GroupherServer.CMS.Artiment.Config,
    as: :comment_emotions

  @doc "Delegates GroupherServer.CMS.Artiment.Config.emotions/0 through the CMS Context boundary."
  defdelegate list_configured_artiment_emotions(),
    to: GroupherServer.CMS.Artiment.Config,
    as: :emotions

  @doc "Delegates GroupherServer.CMS.Artiment.Config.threads/0 through the CMS Context boundary."
  defdelegate list_configured_artiment_threads(),
    to: GroupherServer.CMS.Artiment.Config,
    as: :threads

  @doc "按公开定位读取请求社区中的关系和评论。"
  defdelegate mention_page(community, direction, locator, after_cursor, first),
    to: GroupherServer.CMS.Mentions.Public,
    as: :page

  @doc "Reads Artiment status independently of graph relationships."
  defdelegate artiment_status(community, locator),
    to: GroupherServer.CMS.FrontDesk,
    as: :artiment_status

  @doc "Delegates GroupherServer.CMS.Artiment.Threads.article_enums/0 through the CMS Context boundary."
  defdelegate artiment_threads_article_enums(),
    to: GroupherServer.CMS.Artiment.Threads,
    as: :article_enums

  @doc "Delegates GroupherServer.CMS.Assets.complete_upload/1 through the CMS Context boundary."
  defdelegate complete_asset_upload(arg1), to: GroupherServer.CMS.Assets, as: :complete_upload

  @doc "Delegates GroupherServer.CMS.Assets.create_upload_intent/3 through the CMS Context boundary."
  defdelegate create_community_asset_upload_intent(arg1, arg2, arg3),
    to: GroupherServer.CMS.Assets,
    as: :create_upload_intent

  @doc "Delegates GroupherServer.CMS.Assets.delete/4 through the CMS Context boundary."
  defdelegate delete_community_asset(arg1, arg2, arg3, command_id),
    to: GroupherServer.CMS.Assets,
    as: :delete

  @doc "Delegates GroupherServer.CMS.Assets.Endpoints.validate!/0 through the CMS Context boundary."
  defdelegate assets_endpoints_validate!(),
    to: GroupherServer.CMS.Assets.Endpoints,
    as: :validate!

  @doc "Delegates GroupherServer.CMS.Assets.Endpoints.validate!/1 through the CMS Context boundary."
  defdelegate assets_endpoints_validate!(arg1),
    to: GroupherServer.CMS.Assets.Endpoints,
    as: :validate!

  @doc "Delegates GroupherServer.CMS.Assets.Endpoints.validate!/2 through the CMS Context boundary."
  defdelegate assets_endpoints_validate!(arg1, arg2),
    to: GroupherServer.CMS.Assets.Endpoints,
    as: :validate!

  @doc "Delegates GroupherServer.CMS.Assets.origin_info/1 through the CMS Context boundary."
  defdelegate asset_origin_info(arg1), to: GroupherServer.CMS.Assets, as: :origin_info

  @doc "Pages community assets using separate business filters and Pagi parameters."
  defdelegate page_community_assets(community, filter, pagi),
    to: GroupherServer.CMS.Assets,
    as: :page

  @doc "Pages version-owned asset references using Pagi parameters."
  defdelegate page_asset_references(community, asset_id, pagi, actor),
    to: GroupherServer.CMS.Assets,
    as: :refs

  @doc "Delegates GroupherServer.CMS.Assets.register_to_community/4 through the CMS Context boundary."
  defdelegate register_community_asset(arg1, arg2, arg3, command_id),
    to: GroupherServer.CMS.Assets,
    as: :register_to_community

  @doc "Delegates GroupherServer.CMS.Assets.stats/1 through the CMS Context boundary."
  defdelegate community_asset_stats(arg1), to: GroupherServer.CMS.Assets, as: :stats

  @doc "Delegates GroupherServer.CMS.Assets.stats/2 through the CMS Context boundary."
  defdelegate community_asset_stats(arg1, arg2), to: GroupherServer.CMS.Assets, as: :stats

  @doc "Delegates GroupherServer.CMS.Assets.usage/1 through the CMS Context boundary."
  defdelegate community_asset_usage(arg1), to: GroupherServer.CMS.Assets, as: :usage

  @doc "Delegates GroupherServer.CMS.Comments.accept_solution/3 through the CMS Context boundary."
  defdelegate accept_comment_solution(arg1, arg2, command_id),
    to: GroupherServer.CMS.Comments,
    as: :accept_solution

  @doc "Reads a Comment summary in its requested Community."
  defdelegate article_comments_state(thread, article_id, viewer, community_slug),
    to: Comments,
    as: :comments_state

  @doc "Pages the full effective participant relation."
  defdelegate page_comment_participants(thread, article_id, pagi, community_slug),
    to: Comments,
    as: :paged_comments_participants

  @doc "Creates a comment with its non-Post contribution."
  defdelegate create_contributing_comment(thread, article, body_bag, user, command_id),
    to: Comments

  @doc "Replies to a comment with its contribution."
  defdelegate reply_with_contribution(comment, body_bag, user, command_id, community_slug),
    to: Comments

  @doc "Delegates GroupherServer.CMS.Comments.create_comment_result/5 through the CMS Context boundary."
  defdelegate create_comment(thread, article, body_bag, user, command_id),
    to: GroupherServer.CMS.Comments,
    as: :create_comment_result

  @doc """
  Creates a published Post comment and records its contribution intent.

  ## Examples

      CMS.create_published_post_comment(post, body_bag, user, command_id)
  """
  defdelegate create_published_post_comment(post, body_bag, user, command_id),
    to: Comments

  @doc "Delegates GroupherServer.CMS.Comments.delete_comment_result/3 through the CMS Context boundary."
  defdelegate delete_comment(arg1, arg2, command_id),
    to: GroupherServer.CMS.Comments,
    as: :delete_comment_result

  @doc "Deletes a Comment in the Community selected by slug and returns the post-commit mutation result."
  defdelegate delete_comment(arg1, arg2, command_id, arg4),
    to: GroupherServer.CMS.Comments,
    as: :delete_comment_result

  defdelegate restore_comment(comment, user, command_id, community),
    to: GroupherServer.CMS.Comments,
    as: :restore_comment_result

  @doc "Delegates GroupherServer.CMS.Comments.comment_view/1 through the CMS Context boundary."
  defdelegate comment_view(arg1), to: GroupherServer.CMS.Comments, as: :comment_view

  @doc "Delegates GroupherServer.CMS.Comments.comment_view/2 through the CMS Context boundary."
  defdelegate comment_view(arg1, arg2), to: GroupherServer.CMS.Comments, as: :comment_view

  @doc "Builds the typed error for a Comment whose body row is missing."
  def comment_body_not_found_error do
    Comments.ErrorCat.not_exist("comment body not found")
  end

  @doc "Delegates a root's independently paged reply collection through the CMS boundary."
  defdelegate page_comment_replies(comment, community, filter, pagi, user),
    to: GroupherServer.CMS.Comments,
    as: :reply_page

  @doc "Delegates the new CommentPage contract through the CMS Context boundary."
  defdelegate page_comments(arg1, arg2, arg3, arg4, arg5, arg6, arg7),
    to: GroupherServer.CMS.Comments,
    as: :page

  @doc "Pages published Comments through the CMS Context boundary."
  defdelegate page_published_comments(user, thread, filter, pagi, viewer),
    to: GroupherServer.CMS.Comments,
    as: :paged_published_comments

  @doc "Delegates GroupherServer.CMS.Comments.pin_comment/3 through the CMS Context boundary."
  defdelegate pin_comment(arg1, arg2, command_id),
    to: GroupherServer.CMS.Comments,
    as: :pin_comment

  @doc "Delegates GroupherServer.CMS.Comments.reconcile_states/3 through the CMS Context boundary."
  defdelegate reconcile_comment_states(arg1, arg2, arg3),
    to: GroupherServer.CMS.Comments,
    as: :reconcile_states

  @doc "Delegates GroupherServer.CMS.Comments.reply_comment_result/4 through the CMS Context boundary."
  defdelegate reply_to_comment(comment, body_bag, user, command_id),
    to: GroupherServer.CMS.Comments,
    as: :reply_comment_result

  @doc "Replies to a Comment in the Community selected by slug and returns the post-commit mutation result."
  defdelegate reply_to_comment(comment, body_bag, user, command_id, community_slug),
    to: GroupherServer.CMS.Comments,
    as: :reply_comment_result

  @doc "Delegates GroupherServer.CMS.Comments.revoke_solution/3 through the CMS Context boundary."
  defdelegate revoke_comment_solution(arg1, arg2, command_id),
    to: GroupherServer.CMS.Comments,
    as: :revoke_solution

  @doc "Delegates GroupherServer.CMS.Comments.undo_pin_comment/3 through the CMS Context boundary."
  defdelegate unpin_comment(arg1, arg2, command_id),
    to: GroupherServer.CMS.Comments,
    as: :undo_pin_comment

  @doc "Delegates GroupherServer.CMS.Comments.update_comment_result/5 through the CMS Context boundary."
  defdelegate update_comment(arg1, arg2, arg3, arg4, command_id),
    to: GroupherServer.CMS.Comments,
    as: :update_comment_result

  @doc "Updates a Comment at the expected version in the Community selected by slug and returns the post-commit result."
  defdelegate update_comment(arg1, arg2, arg3, arg4, command_id, arg6),
    to: GroupherServer.CMS.Comments,
    as: :update_comment_result

  defdelegate update_comment(
                comment,
                body,
                version,
                actor,
                command_id,
                community,
                annotation_notes,
                item_edits \\ []
              ), to: GroupherServer.CMS.Comments, as: :update_comment_result

  @doc "Delegates GroupherServer.CMS.Comments.viewer_states/3 through the CMS Context boundary."
  defdelegate comment_viewer_states(arg1, arg2, arg3),
    to: GroupherServer.CMS.Comments,
    as: :viewer_states

  @doc "Delegates GroupherServer.CMS.Communities.check_name/1 through the CMS Context boundary."
  defdelegate check_community_slug_availability(arg1),
    to: GroupherServer.CMS.Communities,
    as: :check_name

  @doc "Delegates GroupherServer.CMS.Communities.check_name/2 through the CMS Context boundary."
  defdelegate check_community_slug_availability(arg1, arg2),
    to: GroupherServer.CMS.Communities,
    as: :check_name

  @doc "Delegates GroupherServer.CMS.Communities.count/2 through the CMS Context boundary."
  defdelegate community_count_by_type(arg1, arg2),
    to: GroupherServer.CMS.Communities,
    as: :count

  @doc "Delegates GroupherServer.CMS.Communities.create_category/3 through the CMS Context boundary."
  defdelegate create_community_category(arg1, arg2, command_id),
    to: GroupherServer.CMS.Communities,
    as: :create_category

  @doc "Delegates the approved-Application creation workflow through the CMS Context boundary."
  defdelegate communities_create_from_application(arg1, arg2),
    to: GroupherServer.CMS.Communities,
    as: :create_from_application

  @doc "Delegates GroupherServer.CMS.Communities.create_tag_group/5 through the CMS Context boundary."
  defdelegate create_community_tag_group(arg1, arg2, arg3, arg4, command_id),
    to: GroupherServer.CMS.Communities,
    as: :create_tag_group

  @doc "Delegates GroupherServer.CMS.Communities.create_tag/5 through the CMS Context boundary."
  defdelegate create_community_tag(arg1, arg2, arg3, arg4, command_id),
    to: GroupherServer.CMS.Communities,
    as: :create_tag

  @doc "Delegates GroupherServer.CMS.Communities.create/3 through the CMS Context boundary."
  defdelegate create_community(attrs, actor, command_id),
    to: GroupherServer.CMS.Communities,
    as: :create

  @doc "Delegates GroupherServer.CMS.Communities.delete_category/4 through the CMS Context boundary."
  defdelegate delete_community_category(arg1, arg2, arg3, command_id),
    to: GroupherServer.CMS.Communities,
    as: :delete_category

  @doc "Delegates GroupherServer.CMS.Communities.delete_tag_group/5 through the CMS Context boundary."
  defdelegate delete_community_tag_group(arg1, arg2, arg3, arg4, command_id),
    to: GroupherServer.CMS.Communities,
    as: :delete_tag_group

  @doc "Delegates GroupherServer.CMS.Communities.delete_tag/3 through the CMS Context boundary."
  defdelegate delete_community_tag(arg1, arg2, command_id),
    to: GroupherServer.CMS.Communities,
    as: :delete_tag

  @doc "Delegates GroupherServer.CMS.Communities.fetch/1 through the CMS Context boundary."
  defdelegate fetch_community(arg1), to: GroupherServer.CMS.Communities, as: :fetch

  @doc "Delegates GroupherServer.CMS.Communities.fetch/2 through the CMS Context boundary."
  defdelegate fetch_community(arg1, arg2), to: GroupherServer.CMS.Communities, as: :fetch

  @doc "Delegates GroupherServer.CMS.Communities.fetch/3 through the CMS Context boundary."
  defdelegate fetch_community(arg1, arg2, arg3), to: GroupherServer.CMS.Communities, as: :fetch

  @doc "Checks for members outside a user set in an owner-readable Community."
  defdelegate community_members_outside?(community_ref, excluded_ids, actor),
    to: GroupherServer.CMS.Communities,
    as: :members_outside?

  @doc "Delegates GroupherServer.CMS.Communities.Lifecycle.ensure_created/1 through the CMS Context boundary."
  defdelegate communities_lifecycle_ensure_created(arg1),
    to: GroupherServer.CMS.Communities.Lifecycle,
    as: :ensure_created

  @doc "Delegates GroupherServer.CMS.Communities.Lifecycle.ensure_created/2 through the CMS Context boundary."
  defdelegate communities_lifecycle_ensure_created(arg1, arg2),
    to: GroupherServer.CMS.Communities.Lifecycle,
    as: :ensure_created

  @doc "Delegates GroupherServer.CMS.Communities.mark_setup_failed/4 through the CMS Context boundary."
  defdelegate communities_mark_setup_failed(arg1, arg2, arg3, arg4),
    to: GroupherServer.CMS.Communities,
    as: :mark_setup_failed

  @doc "Delegates GroupherServer.CMS.Communities.members/4 through the CMS Context boundary."
  defdelegate page_community_members(arg1, arg2, arg3, arg4),
    to: GroupherServer.CMS.Communities,
    as: :members

  @doc "Delegates GroupherServer.CMS.Communities.members/5 through the CMS Context boundary."
  defdelegate page_community_members(arg1, arg2, arg3, arg4, arg5),
    to: GroupherServer.CMS.Communities,
    as: :members

  @doc "Delegates GroupherServer.CMS.Communities.categories/0 through the CMS Context boundary."
  defdelegate list_community_categories(),
    to: GroupherServer.CMS.Communities,
    as: :categories

  @doc "Delegates GroupherServer.CMS.Communities.paged/2 through the CMS Context boundary."
  defdelegate page_communities(arg1, arg2), to: GroupherServer.CMS.Communities, as: :paged

  @doc "Delegates GroupherServer.CMS.Communities.paged/3 through the CMS Context boundary."
  defdelegate page_communities(arg1, arg2, arg3), to: GroupherServer.CMS.Communities, as: :paged

  @doc "Delegates GroupherServer.CMS.Communities.reindex_tag_groups/5 through the CMS Context boundary."
  defdelegate reindex_community_tag_groups(arg1, arg2, arg3, arg4, command_id),
    to: GroupherServer.CMS.Communities,
    as: :reindex_tag_groups

  @doc "Delegates GroupherServer.CMS.Communities.reindex_tags_across_groups/5 through the CMS Context boundary."
  defdelegate reindex_tags_across_groups(arg1, arg2, arg3, arg4, command_id),
    to: GroupherServer.CMS.Communities,
    as: :reindex_tags_across_groups

  @doc "Delegates GroupherServer.CMS.Communities.reindex_tags_in_group/6 through the CMS Context boundary."
  defdelegate reindex_tags_in_group(arg1, arg2, arg3, arg4, arg5, command_id),
    to: GroupherServer.CMS.Communities,
    as: :reindex_tags_in_group

  @doc "Delegates GroupherServer.CMS.Communities.release_expired_slug_claims/1 through the CMS Context boundary."
  defdelegate communities_release_expired_slug_claims(arg1),
    to: GroupherServer.CMS.Communities,
    as: :release_expired_slug_claims

  @doc "Delegates GroupherServer.CMS.Communities.request_destroy/1 through the CMS Context boundary."
  defdelegate request_community_destruction(arg1),
    to: GroupherServer.CMS.Communities,
    as: :request_destroy

  @doc "Delegates GroupherServer.CMS.Communities.request_destroy/2 through the CMS Context boundary."
  defdelegate request_community_destruction(arg1, arg2),
    to: GroupherServer.CMS.Communities,
    as: :request_destroy

  @doc "Delegates GroupherServer.CMS.Communities.request_destroy/3 through the CMS Context boundary."
  defdelegate request_community_destruction(arg1, arg2, arg3),
    to: GroupherServer.CMS.Communities,
    as: :request_destroy

  @doc "Delegates retryable Community setup through the CMS Context boundary."
  defdelegate communities_run_setup(arg1, arg2),
    to: GroupherServer.CMS.Communities,
    as: :run_setup

  @doc "Delegates GroupherServer.CMS.Communities.set_category/4 through the CMS Context boundary."
  defdelegate assign_community_category(arg1, arg2, arg3, command_id),
    to: GroupherServer.CMS.Communities,
    as: :set_category

  @doc "Delegates GroupherServer.CMS.Communities.set_tag/4 through the CMS Context boundary."
  defdelegate tag_article(article, tag_id, actor, command_id),
    to: GroupherServer.CMS.Communities,
    as: :set_tag

  @doc "Delegates GroupherServer.CMS.Communities.subscribe/3 through the CMS Context boundary."
  defdelegate subscribe_to_community(arg1, arg2, command_id),
    to: GroupherServer.CMS.Communities,
    as: :subscribe

  @doc "Delegates GroupherServer.CMS.Communities.tag_groups/1 through the CMS Context boundary."
  defdelegate list_community_tag_groups(arg1), to: GroupherServer.CMS.Communities, as: :tag_groups

  @doc "Delegates GroupherServer.CMS.Communities.tag_stats/1 through the CMS Context boundary."
  defdelegate community_tag_stats(arg1), to: GroupherServer.CMS.Communities, as: :tag_stats

  @doc "Delegates GroupherServer.CMS.Communities.tag_stats/3 through the CMS Context boundary."
  defdelegate community_tag_stats(arg1, arg2, arg3),
    to: GroupherServer.CMS.Communities,
    as: :tag_stats

  @doc "Delegates GroupherServer.CMS.Communities.unset_category/4 through the CMS Context boundary."
  defdelegate unassign_community_category(arg1, arg2, arg3, command_id),
    to: GroupherServer.CMS.Communities,
    as: :unset_category

  @doc "Delegates GroupherServer.CMS.Communities.unset_tag/4 through the CMS Context boundary."
  defdelegate untag_article(arg1, arg2, arg3, command_id),
    to: GroupherServer.CMS.Communities,
    as: :unset_tag

  @doc "Delegates GroupherServer.CMS.Communities.unsubscribe/3 through the CMS Context boundary."
  defdelegate unsubscribe_from_community(arg1, arg2, command_id),
    to: GroupherServer.CMS.Communities,
    as: :unsubscribe

  @doc "Delegates GroupherServer.CMS.Communities.update_category/4 through the CMS Context boundary."
  defdelegate update_community_category(arg1, arg2, arg3, command_id),
    to: GroupherServer.CMS.Communities,
    as: :update_category

  @doc "Delegates GroupherServer.CMS.Communities.update_operations/3 through the CMS Context boundary."
  defdelegate communities_update_operations(arg1, arg2, arg3),
    to: GroupherServer.CMS.Communities,
    as: :update_operations

  @doc "Updates the derived Community contribution digest."
  defdelegate communities_update_contribution_digest(community, digest, operation_ref),
    to: GroupherServer.CMS.Communities,
    as: :update_contribution_digest

  @doc "Delegates GroupherServer.CMS.Communities.update_tag_group/6 through the CMS Context boundary."
  defdelegate update_community_tag_group(arg1, arg2, arg3, arg4, arg5, command_id),
    to: GroupherServer.CMS.Communities,
    as: :update_tag_group

  @doc "Delegates GroupherServer.CMS.Communities.update_tag/4 through the CMS Context boundary."
  defdelegate update_community_tag(arg1, arg2, arg3, command_id),
    to: GroupherServer.CMS.Communities,
    as: :update_tag

  @doc "Delegates GroupherServer.CMS.Communities.update/4 through the CMS Context boundary."
  defdelegate update_community(arg1, arg2, arg3, command_id),
    to: GroupherServer.CMS.Communities,
    as: :update

  @doc "Delegates GroupherServer.CMS.CommunityApplications.applicant/1 through the CMS Context boundary."
  defdelegate community_application_applicant(arg1),
    to: GroupherServer.CMS.CommunityApplications,
    as: :applicant

  @doc "Delegates GroupherServer.CMS.CommunityApplications.application_community/1 through the CMS Context boundary."
  defdelegate application_community(arg1),
    to: GroupherServer.CMS.CommunityApplications,
    as: :application_community

  @doc "Delegates GroupherServer.CMS.CommunityApplications.approve/5 through the CMS Context boundary."
  defdelegate approve_community_application(arg1, arg2, arg3, arg4, command_id),
    to: GroupherServer.CMS.CommunityApplications,
    as: :approve

  @doc "Delegates GroupherServer.CMS.CommunityApplications.cancel/4 through the CMS Context boundary."
  defdelegate cancel_community_application(arg1, arg2, arg3, command_id),
    to: GroupherServer.CMS.CommunityApplications,
    as: :cancel

  @doc "Delegates GroupherServer.CMS.CommunityApplications.complete_logo_upload/1 through the CMS Context boundary."
  defdelegate complete_community_application_logo_upload(arg1),
    to: GroupherServer.CMS.CommunityApplications,
    as: :complete_logo_upload

  @doc "Delegates GroupherServer.CMS.CommunityApplications.create_logo_upload_intent/2 through the CMS Context boundary."
  defdelegate create_community_application_logo_upload_intent(arg1, arg2),
    to: GroupherServer.CMS.CommunityApplications,
    as: :create_logo_upload_intent

  @doc "Delegates GroupherServer.CMS.CommunityApplications.event_actor/1 through the CMS Context boundary."
  defdelegate community_application_event_actor(arg1),
    to: GroupherServer.CMS.CommunityApplications,
    as: :event_actor

  @doc "Delegates GroupherServer.CMS.CommunityApplications.events/2 through the CMS Context boundary."
  defdelegate page_community_application_events(arg1, arg2),
    to: GroupherServer.CMS.CommunityApplications,
    as: :events

  @doc "Delegates GroupherServer.CMS.CommunityApplications.expire_due/1 through the CMS Context boundary."
  defdelegate community_applications_expire_due(arg1),
    to: GroupherServer.CMS.CommunityApplications,
    as: :expire_due

  @doc "Delegates GroupherServer.CMS.CommunityApplications.expire_logo_uploads/1 through the CMS Context boundary."
  defdelegate community_applications_expire_logo_uploads(arg1),
    to: GroupherServer.CMS.CommunityApplications,
    as: :expire_logo_uploads

  @doc "Delegates GroupherServer.CMS.CommunityApplications.owned/2 through the CMS Context boundary."
  defdelegate own_community_application(arg1, arg2),
    to: GroupherServer.CMS.CommunityApplications,
    as: :owned

  @doc "Delegates GroupherServer.CMS.CommunityApplications.logo_origin/1 through the CMS Context boundary."
  defdelegate community_application_logo_origin(arg1),
    to: GroupherServer.CMS.CommunityApplications,
    as: :logo_origin

  @doc "Delegates GroupherServer.CMS.CommunityApplications.logo/1 through the CMS Context boundary."
  defdelegate community_application_logo(arg1),
    to: GroupherServer.CMS.CommunityApplications,
    as: :logo

  @doc "Delegates GroupherServer.CMS.CommunityApplications.mark_creation_failed/3 through the CMS Context boundary."
  defdelegate community_applications_mark_creation_failed(arg1, arg2, arg3),
    to: GroupherServer.CMS.CommunityApplications,
    as: :mark_creation_failed

  @doc "Delegates GroupherServer.CMS.CommunityApplications.reject/5 through the CMS Context boundary."
  defdelegate reject_community_application(arg1, arg2, arg3, arg4, command_id),
    to: GroupherServer.CMS.CommunityApplications,
    as: :reject

  @doc "Delegates GroupherServer.CMS.CommunityApplications.retry_creation/4 through the CMS Context boundary."
  defdelegate retry_community_application_creation(arg1, arg2, arg3, command_id),
    to: GroupherServer.CMS.CommunityApplications,
    as: :retry_creation

  @doc "Delegates GroupherServer.CMS.CommunityApplications.retry_setup/4 through the CMS Context boundary."
  defdelegate retry_community_application_setup(arg1, arg2, arg3, command_id),
    to: GroupherServer.CMS.CommunityApplications,
    as: :retry_setup

  @doc "Delegates GroupherServer.CMS.CommunityApplications.review_detail/2 through the CMS Context boundary."
  defdelegate community_application_review_detail(arg1, arg2),
    to: GroupherServer.CMS.CommunityApplications,
    as: :review_detail

  @doc "Delegates GroupherServer.CMS.CommunityApplications.review_queue_by_public_filter/2 through the CMS Context boundary."
  defdelegate page_community_application_review_queue_by_public_filter(arg1, arg2, arg3),
    to: GroupherServer.CMS.CommunityApplications,
    as: :review_queue_by_public_filter

  @doc "Delegates GroupherServer.CMS.CommunityApplications.reviewer/1 through the CMS Context boundary."
  defdelegate community_application_reviewer(arg1),
    to: GroupherServer.CMS.CommunityApplications,
    as: :reviewer

  @doc "Delegates GroupherServer.CMS.CommunityApplications.start_review/4 through the CMS Context boundary."
  defdelegate start_community_application_review(arg1, arg2, arg3, command_id),
    to: GroupherServer.CMS.CommunityApplications,
    as: :start_review

  @doc "Delegates GroupherServer.CMS.CommunityApplications.state/1 through the CMS Context boundary."
  defdelegate community_application_state(arg1),
    to: GroupherServer.CMS.CommunityApplications,
    as: :state

  @doc "Delegates GroupherServer.CMS.CommunityApplications.submit/3 through the CMS Context boundary."
  defdelegate submit_community_application(arg1, arg2, arg3),
    to: GroupherServer.CMS.CommunityApplications,
    as: :submit

  @doc "Delegates GroupherServer.CMS.Dashboard.save_custom_theme_preset/4 through the CMS Context boundary."
  defdelegate save_custom_theme_preset(arg1, arg2, arg3, command_id),
    to: GroupherServer.CMS.Dashboard,
    as: :save_custom_theme_preset

  @doc "Delegates GroupherServer.CMS.Dashboard.select_theme_preset/4 through the CMS Context boundary."
  defdelegate select_theme_preset(arg1, arg2, arg3, command_id),
    to: GroupherServer.CMS.Dashboard,
    as: :select_theme_preset

  @doc "Delegates GroupherServer.CMS.Dashboard.update/3 through the CMS Context boundary."
  defdelegate update_dashboard(arg1, arg2, arg3), to: GroupherServer.CMS.Dashboard, as: :update

  @doc "Delegates GroupherServer.CMS.Dashboard.update/4 through the CMS Context boundary."
  defdelegate update_dashboard(arg1, arg2, arg3, command_id),
    to: GroupherServer.CMS.Dashboard,
    as: :update

  @doc "Delegates GroupherServer.CMS.Dashboard.update/5 through the CMS Context boundary."
  defdelegate update_dashboard(arg1, arg2, arg3, arg4, command_id),
    to: GroupherServer.CMS.Dashboard,
    as: :update

  @doc "Delegates GroupherServer.CMS.DocCover.add_card/4 through the CMS Context boundary."
  defdelegate add_doc_cover_card(arg1, arg2, arg3, arg4),
    to: GroupherServer.CMS.DocCover,
    as: :add_card

  @doc "Delegates GroupherServer.CMS.DocCover.pin_doc/4 through the CMS Context boundary."
  defdelegate pin_doc_to_cover(arg1, arg2, arg3, arg4),
    to: GroupherServer.CMS.DocCover,
    as: :pin_doc

  @doc "Delegates GroupherServer.CMS.DocCover.read/1 through the CMS Context boundary."
  defdelegate doc_cover(arg1), to: GroupherServer.CMS.DocCover, as: :read

  @doc "Delegates GroupherServer.CMS.DocCover.read/2 through the CMS Context boundary."
  defdelegate doc_cover(arg1, arg2), to: GroupherServer.CMS.DocCover, as: :read

  @doc "Delegates GroupherServer.CMS.DocCover.read/3 through the CMS Context boundary."
  defdelegate doc_cover(arg1, arg2, arg3), to: GroupherServer.CMS.DocCover, as: :read

  @doc "Delegates GroupherServer.CMS.DocCover.remove_card/4 through the CMS Context boundary."
  defdelegate remove_doc_cover_card(arg1, arg2, arg3, arg4),
    to: GroupherServer.CMS.DocCover,
    as: :remove_card

  @doc "Delegates GroupherServer.CMS.DocCover.reorder_cards/4 through the CMS Context boundary."
  defdelegate reorder_doc_cover_cards(arg1, arg2, arg3, arg4),
    to: GroupherServer.CMS.DocCover,
    as: :reorder_cards

  @doc "Delegates GroupherServer.CMS.DocCover.reorder_pinned_docs/4 through the CMS Context boundary."
  defdelegate reorder_pinned_cover_docs(arg1, arg2, arg3, arg4),
    to: GroupherServer.CMS.DocCover,
    as: :reorder_pinned_docs

  @doc "Delegates GroupherServer.CMS.DocCover.unpin_doc/4 through the CMS Context boundary."
  defdelegate unpin_doc_from_cover(arg1, arg2, arg3, arg4),
    to: GroupherServer.CMS.DocCover,
    as: :unpin_doc

  @doc "Delegates GroupherServer.CMS.DocCover.update_card_appearance/5 through the CMS Context boundary."
  defdelegate update_doc_cover_card_appearance(arg1, arg2, arg3, arg4, arg5),
    to: GroupherServer.CMS.DocCover,
    as: :update_card_appearance

  @doc "Delegates GroupherServer.CMS.DocCover.update_pinned_doc_appearance/5 through the CMS Context boundary."
  defdelegate update_pinned_doc_appearance(arg1, arg2, arg3, arg4, arg5),
    to: GroupherServer.CMS.DocCover,
    as: :update_pinned_doc_appearance

  @doc "创建社区内独立管理的文档集合。"
  defdelegate create_docs_collection(community, attrs, actor, command_id),
    to: GroupherServer.CMS.Docs.Commands.CreateCollection,
    as: :execute

  @doc "设置社区默认文档入口，不改变原集合及其历史。"
  defdelegate set_default_docs_collection(community, collection_id, actor, command_id),
    to: GroupherServer.CMS.Docs.Commands.SetDefaultCollection,
    as: :execute

  @doc "解析社区内显式选择的文档集合。"
  defdelegate docs_collection_target(community, id),
    to: GroupherServer.CMS.Docs.Collections,
    as: :target

  @doc "列出公开文档入口及其默认集合。"
  defdelegate docs_collections(community, actor \\ nil),
    to: GroupherServer.CMS.Docs.Collections,
    as: :navigation

  @doc "Delegates GroupherServer.CMS.DocTree.read_public/2 through the CMS Context boundary."
  defdelegate public_doc_tree(arg1, actor \\ nil),
    to: GroupherServer.CMS.DocTree,
    as: :read_public

  @doc "按已选集合及逻辑节点读取公开 Page。"
  defdelegate public_doc_node(community, node_id, actor \\ nil),
    to: GroupherServer.CMS.DocTree,
    as: :read_public_node

  @doc "Reads an authorized Docs publication queue."
  defdelegate save_docs_queue_copy(
                community,
                queue_revision,
                article_id,
                work_revision,
                attrs,
                actor,
                command_id
              ), to: GroupherServer.CMS.DocTree.Commands.SaveQueue, as: :execute

  @doc "Merges the selected default Doc revision into its queued copy using the supplied conflict choices."
  defdelegate merge_docs_queue_copy(
                community,
                queue_revision,
                article_id,
                default_revision,
                work_revision,
                choices,
                actor,
                command_id
              ), to: GroupherServer.CMS.DocTree.Commands.MergeQueue, as: :execute

  @doc "Reads one Article's existing Docs Queue member through its scoped reader."
  defdelegate docs_queue_member(community, article_id, actor),
    to: GroupherServer.CMS.DocTree.Commands.QueueAccess,
    as: :read_member

  @doc "Reads the default working copy and public snapshot, when present, without creating a copy."
  defdelegate doc_editor(community, article_id, actor),
    to: GroupherServer.CMS.DocTree.DefaultCopy,
    as: :read

  @doc "Returns the default working copy or creates it from the specified current public snapshot."
  defdelegate begin_doc_edit(community, article_id, snapshot_id, actor, command_id),
    to: GroupherServer.CMS.DocTree.Commands.BeginEdit,
    as: :execute

  @doc "Reads the working tree and its tree and queue revisions without initializing an empty queue."
  defdelegate docs_workspace_tree(community, actor),
    to: GroupherServer.CMS.DocTree.WorkspaceRead,
    as: :read

  defdelegate preview_docs_dequeue(community, revision, ids, actor),
    to: GroupherServer.CMS.DocTree.Publish.Queue.DequeuePreview,
    as: :read

  @doc "Previews the subtree deletion and any required discard confirmation at the given tree and queue revisions."
  defdelegate preview_docs_workspace_deletion(
                community,
                tree_revision,
                queue_revision,
                node_id,
                actor
              ),
              to: GroupherServer.CMS.DocTree.WorkspaceDeletePreview,
              as: :read

  @doc "Permanently removes an unreferenced Docs trash action after checking the queue revision."
  defdelegate purge_docs_workspace_trash(community, revision, action_id, actor, command_id),
    to: GroupherServer.CMS.DocTree.Commands.PurgeWorkspaceTrash,
    as: :execute

  @doc "Seals the plan and content snapshots for the specified queue revision without publishing them."
  defdelegate approve_docs_queue(community, revision, actor, command_id),
    to: GroupherServer.CMS.DocTree.Commands.ApproveQueue,
    as: :execute

  @doc "Reads the Doc's post-publish conflict and current revisions, or returns nil when no conflict exists."
  defdelegate doc_post_publish_conflict(community, article_id, actor),
    to: GroupherServer.CMS.DocTree.PostPublishConflictRead,
    as: :read

  @doc "Resolves a conflict on the default working copy against the specified revision and public snapshot."
  defdelegate resolve_doc_post_publish_conflict(
                community,
                article_id,
                working_copy_id,
                default_revision,
                public_snapshot_id,
                choices,
                actor,
                command_id
              ), to: GroupherServer.CMS.DocTree.Commands.ResolvePostPublish, as: :execute

  @doc "Restores all nodes and Docs in one trash action at the requested parent and position, or restores none."
  defdelegate restore_docs_workspace_node(
                community,
                tree_revision,
                queue_revision,
                action_id,
                record_revision,
                parent,
                index,
                actor,
                command_id
              ), to: GroupherServer.CMS.DocTree.Commands.RestoreWorkspaceNode, as: :execute

  @doc "Trashes the subtree at the expected tree and queue revisions, checking discard confirmation when required."
  defdelegate delete_docs_workspace_node(
                community,
                tree_revision,
                queue_revision,
                node_id,
                confirmation,
                actor,
                command_id
              ), to: GroupherServer.CMS.DocTree.Commands.DeleteWorkspaceNode, as: :execute

  @doc "Removes selected Docs from the specified queue revision, checking confirmation for edits that would be lost."
  defdelegate dequeue_docs(community, revision, ids, confirmation, actor, command_id),
    to: GroupherServer.CMS.DocTree.Commands.Dequeue,
    as: :execute

  @doc "Moves a working-tree node to the requested parent and position and reconciles its queued position when applicable."
  defdelegate move_docs_workspace_node(
                community,
                revision,
                node_id,
                parent,
                position,
                actor,
                command_id
              ), to: GroupherServer.CMS.DocTree.Commands.MoveWorkspaceNode, as: :execute

  @doc "Updates working-tree node metadata and stages the corresponding change if the node is visible in the queue."
  defdelegate update_docs_workspace_node(community, revision, node_id, patch, actor, command_id),
    to: GroupherServer.CMS.DocTree.Commands.UpdateWorkspaceNode,
    as: :execute

  @doc "Duplicates a workspace page or link as a new sibling without changing the queue or the public tree."
  defdelegate duplicate_docs_workspace_node(community, revision, node_id, actor, command_id),
    to: GroupherServer.CMS.DocTree.Commands.DuplicateWorkspaceNode,
    as: :execute

  @doc "Creates a node at the expected tree revision and creates a default working copy for a new page."
  defdelegate create_docs_workspace_node(community, revision, attrs, actor, command_id),
    to: GroupherServer.CMS.DocTree.Commands.CreateWorkspaceNode,
    as: :execute

  @doc "Stages the selected default Doc copies and their required directory nodes in the publish queue."
  defdelegate enqueue_docs(community, revision, entries, actor, command_id),
    to: GroupherServer.CMS.DocTree.Commands.Enqueue,
    as: :execute

  @doc "Resolves the Article visible to an Activity reader."
  defdelegate articles_activity_access(article, actor),
    to: GroupherServer.CMS.Articles.ActivityAccess,
    as: :authorize_read

  @doc "Returns communities where the viewer has the Insights Passport grant."
  defdelegate insights_granted_community_slugs(viewer),
    to: GroupherServer.CMS.Insights,
    as: :passport_granted_community_slugs

  @doc "Returns the error for a Docs operation based on state that is no longer current."
  defdelegate docs_state_conflict(), to: GroupherServer.CMS.ErrorCat
  defdelegate article_public_head_conflict(), to: GroupherServer.CMS.ErrorCat

  @doc "Returns a stale Docs queue version error."
  defdelegate docs_queue_version_conflict(), to: GroupherServer.CMS.ErrorCat

  @doc "Returns a stale Docs queue copy revision error."
  defdelegate docs_queue_copy_revision_conflict(), to: GroupherServer.CMS.ErrorCat

  @doc "Returns the error for an invalid conflict resolution choice."
  defdelegate docs_invalid_merge_choice(), to: GroupherServer.CMS.ErrorCat

  @doc "Returns the error for attempting to approve an empty queue or one that does not require approval."
  defdelegate docs_approval_not_allowed(), to: GroupherServer.CMS.ErrorCat

  @doc "Returns the error for a contributor approving their own queue when self-approval is disabled."
  defdelegate docs_self_approval_forbidden(), to: GroupherServer.CMS.ErrorCat

  @doc "Returns the error for publishing without a valid approval for the current queue."
  defdelegate docs_approval_required(), to: GroupherServer.CMS.ErrorCat

  @doc "Returns the error for an operation that would discard queued changes without confirmation."
  defdelegate docs_discard_confirmation_required(), to: GroupherServer.CMS.ErrorCat

  @doc "Returns the error when a discard confirmation no longer matches the proposed changes."
  defdelegate docs_discard_confirmation_stale(), to: GroupherServer.CMS.ErrorCat

  @doc "Returns the error when a restored node ID already exists in the target tree."
  defdelegate docs_restore_node_conflict(), to: GroupherServer.CMS.ErrorCat

  @doc "Returns the error when deletion would also remove a queued node outside the selected workspace subtree."
  defdelegate docs_delete_diverged_tree(), to: GroupherServer.CMS.ErrorCat

  @doc "Returns the error when a reference prevents a Docs trash action from being purged."
  defdelegate docs_trash_in_use(), to: GroupherServer.CMS.ErrorCat

  @doc "Reads the authorized queue members, staged tree changes and revision without initializing an empty queue."
  defdelegate docs_publish_queue(community, actor),
    to: GroupherServer.CMS.DocTree.Publish.QueueRead,
    as: :read

  @doc "为当前队列生成发布影响与确认凭据。"
  defdelegate docs_impact(community, actor), to: GroupherServer.CMS.Docs.Impact, as: :preview

  @doc "查询指定文档已有的镜像范围。"
  defdelegate docs_article_impact(community, ids, actor),
    to: GroupherServer.CMS.Docs.Impact,
    as: :for_articles

  @doc "在目标目录中建立共享文章的镜像。"
  defdelegate mirror_docs_page(community, revision, attrs, actor, command_id),
    to: GroupherServer.CMS.Docs.Commands.MirrorPage,
    as: :execute

  @doc "明确解除已撤下的社区绑定，保留共享正文及历史。"
  defdelegate unbind_docs_page(community, attrs, actor, command_id),
    to: GroupherServer.CMS.DocTree.Commands.UnbindPage,
    as: :execute

  @doc "发布范围有变化时要求重新确认。"
  defdelegate docs_impact_confirmation_required(), to: GroupherServer.CMS.ErrorCat

  @doc "按队列版本和确认的受众范围发布文档。"
  defdelegate release_docs_queue(community, revision, actor, command_id, impact_token),
    to: GroupherServer.CMS.DocTree.Commands.ReleaseQueue,
    as: :execute

  @doc "判断社区是否启用了给定文章板块。"
  defdelegate community_thread_enabled?(community, thread),
    to: GroupherServer.CMS.Communities.Enable,
    as: :thread?

  @doc "读取社区当前生效的分页配置。"
  defdelegate community_pagination_mode(slug),
    to: GroupherServer.CMS.Dashboard.PagiMode,
    as: :for_community

  @doc "生成文章的公开路径。"
  defdelegate article_url(target), to: GroupherServer.CMS.FrontDesk

  @doc "Delegates GroupherServer.CMS.FrontDesk.community/1 through the CMS Context boundary."
  defdelegate resolve_community_ref(arg1), to: GroupherServer.CMS.FrontDesk, as: :community

  @doc "Delegates GroupherServer.CMS.FrontDesk.community/2 through the CMS Context boundary."
  defdelegate resolve_community_ref(arg1, arg2), to: GroupherServer.CMS.FrontDesk, as: :community

  @doc "Delegates GroupherServer.CMS.FrontDesk.community/3 through the CMS Context boundary."
  defdelegate resolve_community_ref(arg1, arg2, arg3),
    to: GroupherServer.CMS.FrontDesk,
    as: :community

  @doc "Delegates GroupherServer.CMS.Gate.ErrorCat.resource_not_found/0 through the CMS Context boundary."
  defdelegate resource_not_found_error(),
    to: GroupherServer.CMS.Gate.ErrorCat,
    as: :resource_not_found

  @doc "Delegates GroupherServer.CMS.Gate.ErrorCat.resource_not_found/1 through the CMS Context boundary."
  defdelegate resource_not_found_error(arg1),
    to: GroupherServer.CMS.Gate.ErrorCat,
    as: :resource_not_found

  @doc "Delegates GroupherServer.CMS.Interactions.article_states_for_paths/2 through the CMS Context boundary."
  defdelegate article_interaction_states_for_paths(arg1, arg2),
    to: GroupherServer.CMS.Interactions,
    as: :article_states_for_paths

  @doc "Delegates GroupherServer.CMS.Interactions.article_states_for_paths/3 through the CMS Context boundary."
  defdelegate article_interaction_states_for_paths(arg1, arg2, arg3),
    to: GroupherServer.CMS.Interactions,
    as: :article_states_for_paths

  @doc "Delegates GroupherServer.CMS.Interactions.collect/3 through the CMS Context boundary."
  defdelegate interactions_collect(arg1, arg2, arg3),
    to: GroupherServer.CMS.Interactions,
    as: :collect

  @doc "Delegates GroupherServer.CMS.Interactions.collected_users/2 through the CMS Context boundary."
  defdelegate page_article_collectors(arg1, arg2),
    to: GroupherServer.CMS.Interactions,
    as: :collected_users

  @doc "Delegates GroupherServer.CMS.Interactions.counts/1 through the CMS Context boundary."
  defdelegate interactions_counts(arg1), to: GroupherServer.CMS.Interactions, as: :counts

  @doc "Delegates GroupherServer.CMS.Interactions.emotion_result/4 through the CMS Context boundary."
  defdelegate add_reaction(arg1, arg2, arg3, arg4),
    to: GroupherServer.CMS.Interactions,
    as: :emotion_result

  @doc "Delegates GroupherServer.CMS.Interactions.article_state/2 through the CMS Context boundary."
  defdelegate interactions_article_state(arg1, arg2),
    to: GroupherServer.CMS.Interactions,
    as: :article_state

  @doc "Delegates GroupherServer.CMS.Interactions.undo_collect/3 through the CMS Context boundary."
  defdelegate interactions_undo_collect(arg1, arg2, arg3),
    to: GroupherServer.CMS.Interactions,
    as: :undo_collect

  @doc "Delegates GroupherServer.CMS.Interactions.undo_emotion_result/4 through the CMS Context boundary."
  defdelegate remove_reaction(arg1, arg2, arg3, arg4),
    to: GroupherServer.CMS.Interactions,
    as: :undo_emotion_result

  @doc "Delegates GroupherServer.CMS.Interactions.undo_upvote_result/3 through the CMS Context boundary."
  defdelegate remove_upvote(arg1, arg2, arg3),
    to: GroupherServer.CMS.Interactions,
    as: :undo_upvote_result

  @doc "Delegates GroupherServer.CMS.Interactions.upvote_result/3 through the CMS Context boundary."
  defdelegate upvote(arg1, arg2, arg3),
    to: GroupherServer.CMS.Interactions,
    as: :upvote_result

  @doc "Delegates GroupherServer.CMS.Interactions.upvoted_users/2 through the CMS Context boundary."
  defdelegate page_upvoters(arg1, arg2),
    to: GroupherServer.CMS.Interactions,
    as: :upvoted_users

  @doc "Reads Article command state through the Interaction owner."
  defdelegate interactions_article_command_state(article, viewer),
    to: GroupherServer.CMS.Interactions,
    as: :article_command_state

  @doc "Delegates GroupherServer.CMS.Interactions.viewer_state/2 through the CMS Context boundary."
  defdelegate interactions_viewer_state(arg1, arg2),
    to: GroupherServer.CMS.Interactions,
    as: :viewer_state

  @doc "Delegates GroupherServer.CMS.Interactions.viewer_state/3 through the CMS Context boundary."
  defdelegate interactions_viewer_state(arg1, arg2, arg3),
    to: GroupherServer.CMS.Interactions,
    as: :viewer_state

  @doc "Delegates GroupherServer.CMS.Model.Embeds.ArticleMeta.default_meta/0 through the CMS Context boundary."
  defdelegate model_embeds_article_meta_default_meta(),
    to: GroupherServer.CMS.Model.Embeds.ArticleMeta,
    as: :default_meta

  @doc "Delegates GroupherServer.CMS.Model.Embeds.CommentEmotion.default_emotions/0 through the CMS Context boundary."
  defdelegate model_embeds_comment_emotion_default_emotions(),
    to: GroupherServer.CMS.Model.Embeds.CommentEmotion,
    as: :default_emotions

  @doc "Delegates GroupherServer.CMS.Model.Embeds.CommentMeta.default_meta/0 through the CMS Context boundary."
  defdelegate model_embeds_comment_meta_default_meta(),
    to: GroupherServer.CMS.Model.Embeds.CommentMeta,
    as: :default_meta

  @doc "Delegates GroupherServer.CMS.Model.Embeds.CommunityMeta.default_meta/0 through the CMS Context boundary."
  defdelegate model_embeds_community_meta_default_meta(),
    to: GroupherServer.CMS.Model.Embeds.CommunityMeta,
    as: :default_meta

  @doc "Delegates GroupherServer.CMS.Outbox.Workflow.perform/2 through the CMS Context boundary."
  defdelegate outbox_workflow_perform(arg1, arg2),
    to: GroupherServer.CMS.Outbox.Workflow,
    as: :perform

  @doc "Delegates GroupherServer.CMS.Press.article/1 through the CMS Context boundary."
  defdelegate press_article(arg1), to: GroupherServer.CMS.Press, as: :article

  @doc "Delegates GroupherServer.CMS.Press.community_rss_feed/1 through the CMS Context boundary."
  defdelegate community_rss_feed(arg1),
    to: GroupherServer.CMS.Press,
    as: :community_rss_feed

  @doc "Delegates GroupherServer.CMS.Press.community_rss_feed/2 through the CMS Context boundary."
  defdelegate community_rss_feed(arg1, arg2),
    to: GroupherServer.CMS.Press,
    as: :community_rss_feed

  @doc "Delegates GroupherServer.CMS.Press.config/1 through the CMS Context boundary."
  defdelegate press_config(arg1), to: GroupherServer.CMS.Press, as: :config

  @doc "Delegates GroupherServer.CMS.Press.site_manifest/1 through the CMS Context boundary."
  defdelegate press_site_manifest(arg1), to: GroupherServer.CMS.Press, as: :site_manifest

  @doc "Delegates GroupherServer.CMS.Press.thread_rss_feed/2 through the CMS Context boundary."
  defdelegate thread_rss_feed(arg1, arg2),
    to: GroupherServer.CMS.Press,
    as: :thread_rss_feed

  @doc "Delegates GroupherServer.CMS.Press.thread_rss_feed/3 through the CMS Context boundary."
  defdelegate thread_rss_feed(arg1, arg2, arg3),
    to: GroupherServer.CMS.Press,
    as: :thread_rss_feed

  @doc "Delegates GroupherServer.CMS.Press.update_config/4 through the CMS Context boundary."
  defdelegate update_press_config(arg1, arg2, arg3, command_id),
    to: GroupherServer.CMS.Press,
    as: :update_config

  @doc "Delegates GroupherServer.CMS.SearchArtiments.search/1 through the CMS Context boundary."
  defdelegate search_artiments(arg1, arg2),
    to: GroupherServer.CMS.SearchArtiments,
    as: :search

  @doc "Delegates GroupherServer.CMS.Search.community/1 through the CMS Context boundary."
  defdelegate search_communities(arg1), to: GroupherServer.CMS.Search, as: :community

  @doc "Delegates GroupherServer.CMS.Search.community/2 through the CMS Context boundary."
  defdelegate search_communities(arg1, arg2), to: GroupherServer.CMS.Search, as: :community

  @doc "Delegates GroupherServer.CMS.Search.community/3 through the CMS Context boundary."
  defdelegate search_communities(arg1, arg2, arg3), to: GroupherServer.CMS.Search, as: :community

  @doc "Delegates GroupherServer.CMS.Snapshot.perform_refresh/3 through the CMS Context boundary."
  defdelegate snapshot_perform_refresh(arg1, arg2, arg3),
    to: GroupherServer.CMS.Snapshot,
    as: :perform_refresh

  @doc "Delegates GroupherServer.CMS.Trash.permanently_delete_action_in_scope/4 through the CMS Context boundary."
  defdelegate permanently_delete_trash_action_in_scope(arg1, arg2, arg3, arg4),
    to: GroupherServer.CMS.Trash,
    as: :permanently_delete_action_in_scope

  @doc "Delegates GroupherServer.CMS.Trash.permanently_delete_action_in_scope/5 through the CMS Context boundary."
  defdelegate permanently_delete_trash_action_in_scope(arg1, arg2, arg3, arg4, arg5),
    to: GroupherServer.CMS.Trash,
    as: :permanently_delete_action_in_scope

  @doc "Delegates GroupherServer.CMS.Trash.purge_due/0 through the CMS Context boundary."
  defdelegate trash_purge_due(), to: GroupherServer.CMS.Trash, as: :purge_due

  @doc "Delegates GroupherServer.CMS.Trash.purge_due/1 through the CMS Context boundary."
  defdelegate trash_purge_due(arg1), to: GroupherServer.CMS.Trash, as: :purge_due

  @doc "Delegates GroupherServer.CMS.ViewTracker.track/3 through the CMS Context boundary."
  defdelegate track_article_view(arg1, arg2, arg3), to: GroupherServer.CMS.ViewTracker, as: :track

  @doc "Delegates GroupherServer.CMS.ViewTracker.track/4 through the CMS Context boundary."
  defdelegate track_article_view(arg1, arg2, arg3, arg4),
    to: GroupherServer.CMS.ViewTracker,
    as: :track

  @doc "Delegates GroupherServer.CMS.ViewTracker.viewer_states_for_paths/2 through the CMS Context boundary."
  defdelegate article_view_states_for_paths(arg1, arg2),
    to: GroupherServer.CMS.ViewTracker,
    as: :viewer_states_for_paths

  @doc "Delegates GroupherServer.CMS.ViewTracker.viewer_states_for_paths/3 through the CMS Context boundary."
  defdelegate article_view_states_for_paths(arg1, arg2, arg3),
    to: GroupherServer.CMS.ViewTracker,
    as: :viewer_states_for_paths

  @doc "Delegates GroupherServer.CMS.Wallpaper.batch_published?/1 through the CMS Context boundary."
  defdelegate wallpaper_batch_published?(arg1),
    to: GroupherServer.CMS.Wallpaper,
    as: :batch_published?

  @doc "Delegates GroupherServer.CMS.Wallpaper.prepare_upload/3 through the CMS Context boundary."
  defdelegate prepare_wallpaper_upload(arg1, arg2, arg3),
    to: GroupherServer.CMS.Wallpaper,
    as: :prepare_upload

  @doc "Delegates GroupherServer.CMS.Wallpaper.publish/3 through the CMS Context boundary."
  defdelegate publish_wallpaper(arg1, arg2, arg3), to: GroupherServer.CMS.Wallpaper, as: :publish

  @doc "Delegates GroupherServer.CMS.Wallpaper.reconcile_lifecycle/0 through the CMS Context boundary."
  defdelegate wallpaper_reconcile_lifecycle(),
    to: GroupherServer.CMS.Wallpaper,
    as: :reconcile_lifecycle

  @doc "Delegates GroupherServer.CMS.Wallpaper.restore_snapshot/3 through the CMS Context boundary."
  defdelegate restore_wallpaper_snapshot(arg1, arg2, arg3),
    to: GroupherServer.CMS.Wallpaper,
    as: :restore_snapshot

  @doc "Delegates GroupherServer.CMS.Wallpaper.wallpaper_history/2 through the CMS Context boundary."
  defdelegate list_wallpaper_history(arg1, arg2),
    to: GroupherServer.CMS.Wallpaper,
    as: :wallpaper_history

  @doc "Delegates GroupherServer.CMS.Wallpaper.wallpaper_settings/1 through the CMS Context boundary."
  defdelegate wallpaper_settings(arg1),
    to: GroupherServer.CMS.Wallpaper,
    as: :wallpaper_settings

  @doc "Reads authorized Wallpaper editor settings."
  defdelegate wallpaper_editor_settings(community_id, actor),
    to: GroupherServer.CMS.Wallpaper,
    as: :editor_settings

  @doc "Reads authorized Wallpaper editor history."
  defdelegate wallpaper_editor_history(community_id, theme, actor),
    to: GroupherServer.CMS.Wallpaper,
    as: :editor_history

  @doc "Delegates GroupherServer.CMS.Wallpaper.wallpaper/1 through the CMS Context boundary."
  defdelegate wallpaper(arg1), to: GroupherServer.CMS.Wallpaper, as: :wallpaper

  @doc "Delegates CMS.Command.execute/2 through the CMS Context boundary."
  defdelegate command_execute(arg1, arg2), to: GroupherServer.CMS.Command, as: :execute

  @doc "Delegates CMS.Interactions.Persist.find_collect/2 through the CMS Context boundary."
  defdelegate interactions_persist_find_collect(arg1, arg2),
    to: GroupherServer.CMS.Interactions.Persist,
    as: :find_collect

  @doc "Attaches an account folder to an existing collect fact."
  defdelegate interactions_attach_collect_folder(article, user, folder),
    to: GroupherServer.CMS.Interactions,
    as: :attach_collect_folder

  @doc "Delegates CMS.Interactions.Persist.detach_collect_folder/2 through the CMS Context boundary."
  defdelegate interactions_persist_detach_collect_folder(arg1, arg2),
    to: GroupherServer.CMS.Interactions.Persist,
    as: :detach_collect_folder

  @doc "Delegates CMS.QueryBuilder.filter_pack/2 through the CMS Context boundary."
  defdelegate query_builder_filter_pack(arg1, arg2),
    to: GroupherServer.CMS.QueryBuilder,
    as: :filter_pack

  @doc "Delegates CMS.Gate.Context.Scope.Article.draft/1 through the CMS Context boundary."
  defdelegate gate_context_scope_article_draft(arg1),
    to: GroupherServer.CMS.Gate.Context.Scope.Article,
    as: :draft

  @doc "Delegates CMS.Gate.Context.Scope.Article.draft/2 through the CMS Context boundary."
  defdelegate gate_context_scope_article_draft(arg1, arg2),
    to: GroupherServer.CMS.Gate.Context.Scope.Article,
    as: :draft

  @doc "Delegates CMS.Gate.Context.Scope.Article.draft/3 through the CMS Context boundary."
  defdelegate gate_context_scope_article_draft(arg1, arg2, arg3),
    to: GroupherServer.CMS.Gate.Context.Scope.Article,
    as: :draft

  @doc "Delegates CMS.Articles.ErrorCat.not_exist/0 through the CMS Context boundary."
  defdelegate articles_error_cat_not_exist(),
    to: GroupherServer.CMS.Articles.ErrorCat,
    as: :not_exist

  @doc "Delegates CMS.Articles.ErrorCat.not_exist/1 through the CMS Context boundary."
  defdelegate articles_error_cat_not_exist(arg1),
    to: GroupherServer.CMS.Articles.ErrorCat,
    as: :not_exist

  @doc "Builds a management-scoped Doc workspace read context."
  defdelegate gate_context_scope_doc_draft(policy_mode),
    to: GroupherServer.CMS.Gate.Context.Scope.Doc,
    as: :draft

  @doc "Delegates CMS.Gate.Context.Scope.Article.public/1 through the CMS Context boundary."
  defdelegate gate_context_scope_article_public(arg1),
    to: GroupherServer.CMS.Gate.Context.Scope.Article,
    as: :public

  @doc "Delegates CMS.Gate.Context.Scope.Article.public/2 through the CMS Context boundary."
  defdelegate gate_context_scope_article_public(arg1, arg2),
    to: GroupherServer.CMS.Gate.Context.Scope.Article,
    as: :public

  @doc "Delegates opaque user snapshot membership references through the CMS boundary."
  defdelegate encode_snapshot_member_ref(member),
    to: GroupherServer.CMS.Snapshot.MemberRef,
    as: :encode

  @doc "Attests an explicitly named empty shared-comments database."
  defdelegate comments_schema_generation_bootstrap!(repo, database, generation, source, build),
    to: GroupherServer.CMS.Comments.SchemaGeneration,
    as: :bootstrap!

  @doc "Reads the deployment manifest coordinates for shared-comments admission."
  defdelegate comments_schema_generation_environment(),
    to: GroupherServer.CMS.Comments.SchemaGeneration,
    as: :environment

  @doc "Verifies shared-comments provenance before migration DDL."
  defdelegate comments_schema_generation_verify_before_migration!(repo, opts),
    to: GroupherServer.CMS.Comments.SchemaGeneration,
    as: :verify_before_migration!

  @doc "Marks the verified fresh shared-comments schema ready."
  defdelegate comments_schema_generation_mark_ready!(repo, opts),
    to: GroupherServer.CMS.Comments.SchemaGeneration,
    as: :mark_ready!

  @doc "Builds the explicit all-thread public Comment eligibility context for background delivery."
  defdelegate gate_context_scope_comment_all_public(),
    to: GroupherServer.CMS.Gate.Context.Scope.Comment,
    as: :all_public

  @doc "Builds an explicitly Community-scoped Comment context through the CMS boundary."
  defdelegate gate_context_scope_comment_for_thread(thread, opts),
    to: GroupherServer.CMS.Gate.Context.Scope.Comment,
    as: :for_thread

  @doc "Delegates CMS.Gate.scope/4 through the CMS Context boundary."
  defdelegate gate_scope(arg1, arg2, arg3, arg4), to: GroupherServer.CMS.Gate, as: :scope

  @doc "Builds the public Doc read context."
  defdelegate gate_context_scope_doc_public(),
    to: GroupherServer.CMS.Gate.Context.Scope.Doc,
    as: :public

  @doc "Delegates CMS.Artiment.Matcher.match/1 through the CMS Context boundary."
  defdelegate artiment_matcher_match(arg1), to: GroupherServer.CMS.Artiment.Matcher, as: :match

  @doc "Delegates CMS.Artiment.Matcher.match/3 through the CMS Context boundary."
  defdelegate artiment_matcher_match(arg1, arg2, arg3),
    to: GroupherServer.CMS.Artiment.Matcher,
    as: :match

  @doc "Delegates CMS.Gate.PassportAccess.Authorization.check/2 through the CMS Context boundary."
  defdelegate check_passport_authorization(arg1, arg2),
    to: GroupherServer.CMS.Gate.PassportAccess.Authorization,
    as: :check

  @doc "Delegates CMS.Gate.PassportAccess.Authorization.check/3 through the CMS Context boundary."
  defdelegate check_passport_authorization(arg1, arg2, arg3),
    to: GroupherServer.CMS.Gate.PassportAccess.Authorization,
    as: :check

  @doc "Delegates CMS.Artiment.Matcher.match_interaction/1 through the CMS Context boundary."
  defdelegate artiment_matcher_match_interaction(arg1),
    to: GroupherServer.CMS.Artiment.Matcher,
    as: :match_interaction

  @doc "Delegates CMS.ErrorCat.unexpected_external_response/0 through the CMS Context boundary."
  defdelegate error_cat_unexpected_external_response(),
    to: ErrorCat,
    as: :unexpected_external_response

  @doc """
  Returns the stable error used when a review Lifecycle transition lacks its caller transaction.

  ## Examples

      CMS.error_cat_review_transition_requires_transaction()
      #=> %GroupherServer.ErrorCat.Error{reason: :review_transition_requires_transaction}
  """
  defdelegate error_cat_review_transition_requires_transaction(),
    to: ErrorCat,
    as: :review_transition_requires_transaction

  @doc "Delegates CMS.ErrorCat.unexpected_external_response/1 through the CMS Context boundary."
  defdelegate error_cat_unexpected_external_response(arg1),
    to: ErrorCat,
    as: :unexpected_external_response

  @doc "Returns an unavailable Docs publication read error."
  defdelegate docs_publication_read_unavailable(), to: GroupherServer.CMS.ErrorCat

  @doc "Delegates CMS.ErrorCat.external_unavailable/0 through the CMS Context boundary."
  defdelegate error_cat_external_unavailable(),
    to: ErrorCat,
    as: :external_unavailable

  @doc "Delegates CMS.ErrorCat.external_unavailable/1 through the CMS Context boundary."
  defdelegate error_cat_external_unavailable(arg1),
    to: ErrorCat,
    as: :external_unavailable

  @doc "Delegates CMS.ErrorCat.external_not_found/0 through the CMS Context boundary."
  defdelegate error_cat_external_not_found(),
    to: ErrorCat,
    as: :external_not_found

  @doc "Delegates CMS.ErrorCat.external_not_found/1 through the CMS Context boundary."
  defdelegate error_cat_external_not_found(arg1),
    to: ErrorCat,
    as: :external_not_found

  @doc "Delegates CMS.ErrorCat.not_configured/0 through the CMS Context boundary."
  defdelegate error_cat_not_configured(), to: ErrorCat, as: :not_configured

  @doc "Delegates CMS.ErrorCat.not_configured/1 through the CMS Context boundary."
  defdelegate error_cat_not_configured(arg1), to: ErrorCat, as: :not_configured

  @doc "Delegates CMS.Dashboard.Persist.ensure_dashboard/1 through the CMS Context boundary."
  defdelegate dashboard_persist_ensure_dashboard(arg1),
    to: GroupherServer.CMS.Dashboard.Persist,
    as: :ensure_dashboard

  @doc "Delegates CMS.ErrorCat.community_not_persisted/0 through the CMS Context boundary."
  defdelegate error_cat_community_not_persisted(),
    to: ErrorCat,
    as: :community_not_persisted

  @doc "Delegates CMS.ErrorCat.community_not_persisted/1 through the CMS Context boundary."
  defdelegate error_cat_community_not_persisted(arg1),
    to: ErrorCat,
    as: :community_not_persisted

  @doc "Delegates CMS.Dashboard.Persist.dashboard/1 through the CMS Context boundary."
  defdelegate dashboard_persist_dashboard(arg1),
    to: GroupherServer.CMS.Dashboard.Persist,
    as: :dashboard

  @doc "Delegates CMS.Dashboard.Persist.update_website_id/2 through the CMS Context boundary."
  defdelegate dashboard_persist_update_website_id(arg1, arg2),
    to: GroupherServer.CMS.Dashboard.Persist,
    as: :update_website_id

  @doc "Delegates CMS.ErrorCat.dashboard_not_found/0 through the CMS Context boundary."
  defdelegate error_cat_dashboard_not_found(),
    to: ErrorCat,
    as: :dashboard_not_found

  @doc "Delegates CMS.ErrorCat.dashboard_not_found/1 through the CMS Context boundary."
  defdelegate error_cat_dashboard_not_found(arg1),
    to: ErrorCat,
    as: :dashboard_not_found

  @doc """
  Resolves the public Post and request Community for comment creation.

  ## Examples

      CMS.locate_post_for_comment(article_path, actor)
  """
  defdelegate locate_post_for_comment(article_path, actor),
    to: GroupherServer.CMS.FrontDesk.Article

  @doc "Delegates CMS.FrontDesk.comment/1 through the CMS Context boundary."
  defdelegate front_desk_comment(arg1), to: GroupherServer.CMS.FrontDesk, as: :comment

  @doc "Delegates CMS.FrontDesk.comment/2 through the CMS Context boundary."
  defdelegate front_desk_comment(arg1, arg2), to: GroupherServer.CMS.FrontDesk, as: :comment

  @doc "Delegates CMS.FrontDesk.comment/3 through the CMS Context boundary."
  defdelegate front_desk_comment(arg1, arg2, arg3),
    to: GroupherServer.CMS.FrontDesk,
    as: :comment

  @doc "复核已获站内授权的原发生，返回当前公开定位。"
  defdelegate inbox_target(viewer, fact), to: __MODULE__.InboxTarget, as: :read

  @doc "从已经授权的文章和社区定位生成前台链接。"
  defdelegate front_desk_article_url(target), to: __MODULE__.FrontDesk, as: :article_url

  @doc "读取与 ArticleLite 列表一致的发布摘要。"
  defdelegate front_desk_article_lite(ref), to: GroupherServer.CMS.FrontDesk, as: :article_lite

  defdelegate front_desk_article_lite(ref, opts),
    to: GroupherServer.CMS.FrontDesk,
    as: :article_lite

  defdelegate front_desk_article_lite(ref, actor, opts),
    to: GroupherServer.CMS.FrontDesk,
    as: :article_lite

  @doc "Delegates CMS.FrontDesk.article/1 through the CMS Context boundary."
  defdelegate front_desk_article(arg1), to: GroupherServer.CMS.FrontDesk, as: :article

  @doc "Delegates CMS.FrontDesk.article/2 through the CMS Context boundary."
  defdelegate front_desk_article(arg1, arg2), to: GroupherServer.CMS.FrontDesk, as: :article

  @doc "Delegates CMS.FrontDesk.article/3 through the CMS Context boundary."
  defdelegate front_desk_article(arg1, arg2, arg3),
    to: GroupherServer.CMS.FrontDesk,
    as: :article

  @doc "Delegates an explicitly selected Article Snapshot read through CMS.FrontDesk."
  defdelegate resolve_article_snapshot_ref(article_id, snapshot_id, community, actor),
    to: GroupherServer.CMS.FrontDesk,
    as: :article_snapshot

  @doc "Reads a specific Article snapshot in its Community; admin mode requires edit access, internal mode requires no actor."
  defdelegate resolve_article_snapshot_ref(article_id, snapshot_id, community, actor, opts),
    to: GroupherServer.CMS.FrontDesk,
    as: :article_snapshot

  @doc "Delegates an explicitly selected Article WorkingCopy read through CMS.FrontDesk."
  defdelegate front_desk_article_working_copy(article_id, working_copy_id, community, actor),
    to: GroupherServer.CMS.FrontDesk,
    as: :article_working_copy

  @doc "Reads a specific Article working copy in its Community; admin mode requires edit access, internal mode requires no actor."
  defdelegate front_desk_article_working_copy(
                article_id,
                working_copy_id,
                community,
                actor,
                opts
              ),
              to: GroupherServer.CMS.FrontDesk,
              as: :article_working_copy

  @doc "Delegates CMS.FrontDesk.article_author/1 through the CMS Context boundary."
  defdelegate front_desk_article_author(arg1),
    to: GroupherServer.CMS.FrontDesk,
    as: :article_author

  @doc "Delegates CMS.FrontDesk.article_of/1 through the CMS Context boundary."
  defdelegate article_of(comment), to: GroupherServer.CMS.FrontDesk

  @doc "Delegates CMS.FrontDesk.thread_of/1 through the CMS Context boundary."
  defdelegate front_desk_thread_of(arg1), to: GroupherServer.CMS.FrontDesk, as: :thread_of

  @doc "Delegates CMS.FrontDesk.community_tag/1 through the CMS Context boundary."
  defdelegate front_desk_community_tag(arg1), to: GroupherServer.CMS.FrontDesk, as: :community_tag

  @doc "Delegates CMS.FrontDesk.community_tag/3 through the CMS Context boundary."
  defdelegate front_desk_community_tag(arg1, arg2, arg3),
    to: GroupherServer.CMS.FrontDesk,
    as: :community_tag

  @doc "Delegates CMS.FrontDesk.community_tag_group/1 through the CMS Context boundary."
  defdelegate front_desk_community_tag_group(arg1),
    to: GroupherServer.CMS.FrontDesk,
    as: :community_tag_group

  @doc "Delegates GroupherServer.CMS.Command.Receipt.prune_expired/0 through the CMS Context boundary."
  defdelegate command_receipt_prune_expired(),
    to: GroupherServer.CMS.Command.Receipt,
    as: :prune_expired

  @doc "Delegates GroupherServer.CMS.Command.Receipt.prune_expired/1 through the CMS Context boundary."
  defdelegate command_receipt_prune_expired(arg1),
    to: GroupherServer.CMS.Command.Receipt,
    as: :prune_expired

  @doc "Delegates CMS.Events.emit/2 through the CMS Context boundary."
  defdelegate events_emit(arg1, arg2), to: GroupherServer.CMS.Events, as: :emit

  @doc "Delegates CMS.Events.emit/3 through the CMS Context boundary."
  defdelegate events_emit(arg1, arg2, arg3), to: GroupherServer.CMS.Events, as: :emit

  @doc "Delegates CMS.SearchArtiments.Indexer.upsert_article/2 through the CMS Context boundary."
  defdelegate search_artiments_indexer_upsert_article(arg1, arg2),
    to: GroupherServer.CMS.SearchArtiments.Indexer,
    as: :upsert_article

  @doc "Delegates CMS.SearchArtiments.Indexer.sync_article_metrics/2 through the CMS Context boundary."
  defdelegate search_artiments_indexer_sync_article_metrics(arg1, arg2),
    to: GroupherServer.CMS.SearchArtiments.Indexer,
    as: :sync_article_metrics

  @doc "Delegates CMS.SearchArtiments.Indexer.delete_article/2 through the CMS Context boundary."
  defdelegate search_artiments_indexer_delete_article(arg1, arg2),
    to: GroupherServer.CMS.SearchArtiments.Indexer,
    as: :delete_article

  @doc "Delegates CMS.ViewTracker.cleanup_expired/0 through the CMS Context boundary."
  defdelegate view_tracker_cleanup_expired(),
    to: GroupherServer.CMS.ViewTracker,
    as: :cleanup_expired

  @doc "Delegates CMS.Artiment.Threads.to_atom/1 through the CMS Context boundary."
  defdelegate artiment_threads_to_atom(arg1),
    to: GroupherServer.CMS.Artiment.Threads,
    as: :to_atom

  @doc "Delegates CMS.Artiment.Threads.enums/0 through the CMS Context boundary."
  defdelegate artiment_threads_enums(), to: GroupherServer.CMS.Artiment.Threads, as: :enums

  @doc "Delegates CMS.ErrorCat.invalid_notify_payload/0 through the CMS Context boundary."
  defdelegate error_cat_invalid_notify_payload(),
    to: ErrorCat,
    as: :invalid_notify_payload

  @doc "Delegates CMS.ErrorCat.invalid_notify_payload/1 through the CMS Context boundary."
  defdelegate error_cat_invalid_notify_payload(arg1),
    to: ErrorCat,
    as: :invalid_notify_payload

  @doc "Delegates CMS.ErrorCat.invalid_body/0 through the CMS Context boundary."
  defdelegate invalid_body_error(), to: ErrorCat, as: :invalid_body

  @doc "Delegates CMS.ErrorCat.invalid_body/1 through the CMS Context boundary."
  defdelegate invalid_body_error(arg1), to: ErrorCat, as: :invalid_body

  @doc "Delegates CMS.ViewTracker.AnonymousSession.ensure/1 through the CMS Context boundary."
  defdelegate view_tracker_anonymous_session_ensure(arg1),
    to: GroupherServer.CMS.ViewTracker.AnonymousSession,
    as: :ensure

  @doc "Delegates CMS.Communities.ErrorCat.not_exist/0 through the CMS Context boundary."
  defdelegate communities_error_cat_not_exist(),
    to: GroupherServer.CMS.Communities.ErrorCat,
    as: :not_exist

  @doc "Delegates CMS.Communities.ErrorCat.not_exist/1 through the CMS Context boundary."
  defdelegate communities_error_cat_not_exist(arg1),
    to: GroupherServer.CMS.Communities.ErrorCat,
    as: :not_exist

  @doc "Delegates CMS.Comments.ErrorCat.not_exist/0 through the CMS Context boundary."
  defdelegate comments_error_cat_not_exist(),
    to: GroupherServer.CMS.Comments.ErrorCat,
    as: :not_exist

  @doc "Delegates CMS.Comments.ErrorCat.not_exist/1 through the CMS Context boundary."
  defdelegate comments_error_cat_not_exist(arg1),
    to: GroupherServer.CMS.Comments.ErrorCat,
    as: :not_exist

  @doc "Delegates CMS.Gate.PassportAccess.ErrorCat.passport/0 through the CMS Context boundary."
  defdelegate passport_error_cat_passport(),
    to: GroupherServer.CMS.Gate.PassportAccess.ErrorCat,
    as: :passport

  @doc "Delegates CMS.Gate.PassportAccess.ErrorCat.passport/1 through the CMS Context boundary."
  defdelegate passport_error_cat_passport(arg1),
    to: GroupherServer.CMS.Gate.PassportAccess.ErrorCat,
    as: :passport

  @doc "Delegates CMS.Gate.PassportAccess.ErrorCat.unknown_action/0 through the CMS Context boundary."
  defdelegate passport_error_cat_unknown_action(),
    to: GroupherServer.CMS.Gate.PassportAccess.ErrorCat,
    as: :unknown_action

  @doc "Delegates CMS.Gate.PassportAccess.ErrorCat.unknown_action/1 through the CMS Context boundary."
  defdelegate passport_error_cat_unknown_action(arg1),
    to: GroupherServer.CMS.Gate.PassportAccess.ErrorCat,
    as: :unknown_action

  @doc "Delegates CMS.Gate.PassportAccess.ErrorCat.permission_denied/0 through the CMS Context boundary."
  defdelegate permission_denied_error(),
    to: GroupherServer.CMS.Gate.PassportAccess.ErrorCat,
    as: :permission_denied

  @doc "Delegates CMS.Gate.PassportAccess.ErrorCat.permission_denied/1 through the CMS Context boundary."
  defdelegate permission_denied_error(arg1),
    to: GroupherServer.CMS.Gate.PassportAccess.ErrorCat,
    as: :permission_denied

  @doc "Delegates CMS.ErrorCat.missing_thread/0 through the CMS Context boundary."
  defdelegate error_cat_missing_thread(), to: ErrorCat, as: :missing_thread

  @doc "Delegates CMS.ErrorCat.missing_thread/1 through the CMS Context boundary."
  defdelegate error_cat_missing_thread(arg1), to: ErrorCat, as: :missing_thread

  @doc "Delegates CMS.ErrorCat.invalid_article_path/0 through the CMS Context boundary."
  defdelegate error_cat_invalid_article_path(),
    to: ErrorCat,
    as: :invalid_article_path

  @doc "Delegates CMS.ErrorCat.invalid_article_path/1 through the CMS Context boundary."
  defdelegate error_cat_invalid_article_path(arg1),
    to: ErrorCat,
    as: :invalid_article_path

  @doc "Delegates CMS.ErrorCat.missing_community/0 through the CMS Context boundary."
  defdelegate error_cat_missing_community(),
    to: ErrorCat,
    as: :missing_community

  @doc "Delegates CMS.ErrorCat.missing_community/1 through the CMS Context boundary."
  defdelegate error_cat_missing_community(arg1),
    to: ErrorCat,
    as: :missing_community

  @doc "Delegates CMS.Gate.RateLimit.Publish.check/1 through the CMS Context boundary."
  defdelegate gate_rate_limit_publish_check(arg1),
    to: GroupherServer.CMS.Gate.RateLimit.Publish,
    as: :check

  @doc "Delegates CMS.Gate.RateLimit.Publish.check/2 through the CMS Context boundary."
  defdelegate gate_rate_limit_publish_check(arg1, arg2),
    to: GroupherServer.CMS.Gate.RateLimit.Publish,
    as: :check

  @doc "Delegates CMS.Gate.ErrorCat.throttle_interval/0 through the CMS Context boundary."
  defdelegate gate_error_cat_throttle_interval(),
    to: GroupherServer.CMS.Gate.ErrorCat,
    as: :throttle_interval

  @doc "Delegates CMS.Gate.ErrorCat.throttle_interval/1 through the CMS Context boundary."
  defdelegate gate_error_cat_throttle_interval(arg1),
    to: GroupherServer.CMS.Gate.ErrorCat,
    as: :throttle_interval

  @doc "Delegates CMS.Gate.ErrorCat.throttle_hour/0 through the CMS Context boundary."
  defdelegate gate_error_cat_throttle_hour(),
    to: GroupherServer.CMS.Gate.ErrorCat,
    as: :throttle_hour

  @doc "Delegates CMS.Gate.ErrorCat.throttle_hour/1 through the CMS Context boundary."
  defdelegate gate_error_cat_throttle_hour(arg1),
    to: GroupherServer.CMS.Gate.ErrorCat,
    as: :throttle_hour

  @doc "Delegates CMS.Gate.ErrorCat.throttle_day/0 through the CMS Context boundary."
  defdelegate gate_error_cat_throttle_day(),
    to: GroupherServer.CMS.Gate.ErrorCat,
    as: :throttle_day

  @doc "Delegates CMS.Gate.ErrorCat.throttle_day/1 through the CMS Context boundary."
  defdelegate gate_error_cat_throttle_day(arg1),
    to: GroupherServer.CMS.Gate.ErrorCat,
    as: :throttle_day

  @doc "Builds the typed service principal accepted by Import CMS entry points."
  def build_import_service_principal(claims), do: ServicePrincipal.new(claims)

  @doc "Batches Community Tag Group titles for GraphQL field projection."
  defdelegate list_community_tag_group_titles(batch_opts, group_ids),
    to: GroupherServer.CMS.Communities,
    as: :tag_group_titles

  @doc "Lists the built-in Dashboard theme presets."
  defdelegate list_dashboard_theme_presets(),
    to: GroupherServer.CMS.Dashboard.ThemePreset,
    as: :options

  @doc "Lists Dashboard theme presets including a saved custom preset."
  defdelegate list_dashboard_theme_presets(custom),
    to: GroupherServer.CMS.Dashboard.ThemePreset,
    as: :options

  @doc "Returns the saved custom theme's base, if present."
  defdelegate dashboard_custom_theme_base(custom),
    to: GroupherServer.CMS.Dashboard,
    as: :custom_theme_base

  @doc "Resolves Dashboard theme tokens."
  defdelegate resolve_dashboard_theme_tokens(preset, custom),
    to: GroupherServer.CMS.Dashboard.ThemePreset,
    as: :resolve

  @doc "Lists Dashboard analytics providers."
  defdelegate list_dashboard_analytics_providers(),
    to: GroupherServer.CMS.Dashboard.ThirdPartyAnalytics,
    as: :providers

  @doc "Lists enabled valid Dashboard analytics configurations."
  defdelegate list_enabled_dashboard_analytics_configs(configs),
    to: GroupherServer.CMS.Dashboard.ThirdPartyAnalytics,
    as: :enabled_valid_configs

  @doc "发起或恢复社区级导入任务。"
  defdelegate start_doc_import(community, actor, input), to: Import.Entry, as: :start

  @doc "读取当前用户的导入任务。"
  defdelegate doc_import_job(community, job_id, actor), to: Import.Entry, as: :get

  @doc "取消尚未提交的导入任务。"
  defdelegate cancel_doc_import(community, job_id, actor), to: Import.Entry, as: :cancel

  @doc "按新命令重试可恢复的导入失败。"
  defdelegate retry_doc_import(community, job_id, actor, command_id, generation),
    to: Import.Entry,
    as: :retry

  @doc "管理人员读取待复核的历史映射及当前文章证据。"
  defdelegate review_doc_import_mapping(community, actor, input),
    to: Import.MappingDetachment,
    as: :review

  @doc "显式解除单条历史映射并保存可重放的人工审计回执。"
  defdelegate detach_doc_import_mapping(community, actor, input),
    to: Import.MappingDetachment,
    as: :detach

  @doc "保存新版本的目标选择。"
  defdelegate select_doc_import_targets(community, job_id, actor, targets),
    to: Import.Entry,
    as: :select_targets

  @doc "确认当前计划和逐项决定。"
  defdelegate confirm_doc_import(community, job_id, actor, input),
    to: Import.Confirmation,
    as: :confirm

  @doc "登记由 Worker 验证的社区归档。"
  defdelegate register_doc_import_archive(principal, input),
    to: Import.Entry,
    as: :register_archive

  @doc "读取当前权威计划供 Worker 保存不可变预览。"
  defdelegate doc_import_plan(principal, input), to: Import.Entry, as: :plan

  @doc "由已授权的 Worker 领取导入尝试。"
  defdelegate claim_doc_import(principal, input), to: Import.Entry, as: :claim

  @doc "核验分析完成凭据并转入审核。"
  defdelegate complete_doc_import(principal, input), to: Import.Entry, as: :complete

  @doc "记录当前导入尝试的失败。"
  defdelegate fail_doc_import(principal, input), to: Import.Entry, as: :fail

  @doc "读取当前计划中唯一操作的正文、导航和资源三方差异。"
  defdelegate doc_import_difference(community, job_id, actor, input),
    to: Import.Difference,
    as: :read

  @doc "列出当前操作者可访问的导入来源和集合映射。"
  defdelegate doc_import_sources(community, actor), to: Import.Sources, as: :list

  @doc "按来源版本和命令发起 GitHub 更新检查。"
  defdelegate check_doc_import_source(community, actor, input), to: Import.Sources, as: :start

  @doc "在权限和在途任务复核后停用导入连接。"
  defdelegate disconnect_doc_import_source(community, actor, input),
    to: Import.Sources,
    as: :disconnect

  @doc "按执行键恢复单元暂存进度及待提交正文键。"
  defdelegate resume_doc_import(principal, input), to: Import.Staging, as: :resume

  @doc "校验并暂存一批正文，已保存的同一结果可重放。"
  defdelegate stage_doc_import(principal, input), to: Import.Staging, as: :stage

  @doc "在单元事务中提交草稿或重放已保存的回执。"
  defdelegate apply_doc_import(principal, input),
    to: GroupherServer.CMS.DocTree.Workflows.Import,
    as: :apply

  @doc "在读取图片字节前校验当前单元及资源上传权限。"
  defdelegate authorize_doc_import_asset_upload(principal, input),
    to: Import.DocAssets,
    as: :authorize_upload

  @doc "核对来源摘要并暂存私有图片，返回稳定引用。"
  defdelegate stage_doc_import_asset(principal, input, bytes), to: Import.DocAssets, as: :stage

  @doc "按文章、版本和图片引用读取已授权原图。"
  defdelegate read_doc_image(site, actor, article_id, version, ref),
    to: GroupherServer.CMS.Assets.DocImageRead,
    as: :read

  @doc "解析导入请求中的原始 JSON，拒绝重复属性和非法结构。"
  defdelegate decode_doc_import_json(bytes, path), to: Import.NativePackage.JSON, as: :decode

  @doc "核验导出范围并生成预览及可用的下载令牌。"
  defdelegate prepare_doc_export(community, actor, input), to: Import.Export, as: :prepare

  @doc "重新授权后按导出凭据生成文件集合。"
  defdelegate doc_export_package(community, actor, token), to: Import.Export, as: :package

  @doc "交付文件前复核导出权限和选择指纹。"
  defdelegate authorize_doc_export_download(community, actor, token),
    to: Import.Export,
    as: :authorize_download

  @doc "巡查待确认的导入尝试并清理过期暂存图片。"
  defdelegate reconcile_doc_imports(), to: Import.Reconciliation, as: :run

  @doc "将选定导航节点加入当前集合的发布队列。"
  defdelegate enqueue_docs_navigation(
                community,
                tree_revision,
                queue_revision,
                ids,
                actor,
                command_id
              ),
              to: GroupherServer.CMS.DocTree.Commands.EnqueueNavigation,
              as: :execute

  @doc "Delegates CMS.Dashboard.Fields.macro_schema/1 through the CMS Context boundary."
  defdelegate dashboard_field_macro_schema(arg1),
    to: GroupherServer.CMS.Dashboard.Fields,
    as: :macro_schema

  @doc "Delegates CMS.Dashboard.Fields.enum_values/1 through the CMS Context boundary."
  defdelegate list_dashboard_field_enum_values(arg1),
    to: GroupherServer.CMS.Dashboard.Fields,
    as: :enum_values

  @doc "Delegates CMS.Dashboard.Fields.rainbow_colors/0 through the CMS Context boundary."
  defdelegate list_dashboard_rainbow_colors(),
    to: GroupherServer.CMS.Dashboard.Fields,
    as: :rainbow_colors

  @doc "Delegates CMS.Dashboard.KanbanBoards.values_list/0 through the CMS Context boundary."
  defdelegate list_dashboard_kanban_boards(),
    to: GroupherServer.CMS.Dashboard.KanbanBoards,
    as: :values_list

  @doc "Reads a version-bound Docs site preview."
  defdelegate preview_docs_queue(site, actor, opts),
    to: GroupherServer.CMS.DocTree.Publication,
    as: :preview

  @doc "Reads the explicit public or approval comparison."
  defdelegate docs_approval_diff(site, actor, opts),
    to: GroupherServer.CMS.DocTree.Publication,
    as: :diff

  @doc "Reads paginated Docs releases."
  defdelegate list_docs_release_history(site, actor, opts),
    to: GroupherServer.CMS.DocTree.Publication,
    as: :releases

  @doc "Reads one immutable Docs release."
  defdelegate docs_release_detail(site, actor, id, article_id),
    to: GroupherServer.CMS.DocTree.Publication,
    as: :release

  @doc "Reads a Doc's retained Snapshot history."
  defdelegate list_doc_snapshot_history(site, actor, id, opts),
    to: GroupherServer.CMS.DocTree.Publication,
    as: :snapshots

  @doc "Reads only the actor's approval status notices."
  defdelegate list_doc_publication_notices(site, actor),
    to: GroupherServer.CMS.DocTree.Publication.Notifications,
    as: :read

  @doc "Configures the independent Docs approval policy."
  defdelegate configure_docs_queue(site, revision, required, self_approval, actor, command_id),
    to: GroupherServer.CMS.DocTree.Commands.ConfigureQueue,
    as: :execute

  @doc "Reads approval policy without content-preview permission."
  defdelegate docs_queue_policy(site, actor),
    to: GroupherServer.CMS.DocTree.Publication,
    as: :policy

  @doc "Restores a historical Doc Snapshot into the selected default editing session."
  defdelegate restore_doc_snapshot(site, article, snapshot, work, revision, actor, command),
    to: GroupherServer.CMS.DocTree.Commands.RestoreSnapshot,
    as: :execute

  @doc "读取当前用户的社区权限事实并绑定社区 Scope。"
  defdelegate community_passport_scope(actor, community),
    to: __MODULE__.Gate.PassportAccess,
    as: :community_scope

  @doc "列出当前凭据仍可访问的社区和能力。"
  defdelegate authorized_communities(actor, actions),
    to: __MODULE__.Gate.PassportAccess.CredentialScope,
    as: :authorized_communities

  @doc "Pages Community Article Trash through the CMS Context boundary."
  defdelegate page_community_trash(community_ref, actor, thread, pagi),
    to: GroupherServer.CMS.Articles.CommunityTrash,
    as: :page

  @doc "Reads one Community Article Trash record through the CMS Context boundary."
  defdelegate community_trash(community_ref, actor, thread, trash_id),
    to: GroupherServer.CMS.Articles.CommunityTrash,
    as: :get

  @doc "Pages Doc Trash members through the CMS Context boundary."
  defdelegate page_community_trash_doc_members(community, actor, trash_id, revision, pagi),
    to: GroupherServer.CMS.Articles.CommunityTrash,
    as: :doc_members

  @doc "Hides one Community Article through the CMS Context boundary."
  defdelegate hide_community_trash(community_ref, thread, article_id, actor, command_id),
    to: GroupherServer.CMS.Articles.CommunityTrash,
    as: :hide_with_receipt

  @doc "Restores one Community Article through the CMS Context boundary."
  defdelegate restore_community_trash(
                community_ref,
                thread,
                article_id,
                trash_id,
                revision,
                actor,
                command_id
              ),
              to: GroupherServer.CMS.Articles.CommunityTrash,
              as: :restore_with_receipt

  @doc "Reconciles one bounded batch of CMS Outbox wakeups."
  defdelegate reconcile_outbox_schedules(),
    to: GroupherServer.CMS.Outbox.ScheduleCheck,
    as: :reconcile

  @doc "Expires pending Community Admin requests due at the supplied UTC time."
  defdelegate expire_community_admin_requests(now),
    to: GroupherServer.CMS.Communities.Admins.Requests,
    as: :expire_due
end
