defmodule GroupherServer.Subs do
  @moduledoc """
  社区订阅的本人选项、规则生效边界和命令。现役关系仍由 CMS 持有。
  新命令仅在隔离验收时启用。

      调用方 -> Subs -> Commands / Query / Policy
  """

  alias GroupherServer.Subs

  @doc """
  按原发布操作登记正式选版来源。

  ## Examples

      Subs.topic_selection_changed_in_transaction(fact, selection, selection.operation_ref, revision)
  """
  defdelegate topic_selection_changed_in_transaction(fact, selection, operation, revision),
    to: Subs.TopicEvents,
    as: :selection_changed_in_transaction

  @doc """
  按原绑定修订登记正式标签来源。

  ## Examples

      Subs.topic_tags_changed_in_transaction(fact, tag_revision)
  """
  defdelegate topic_tags_changed_in_transaction(fact, row),
    to: Subs.TopicEvents,
    as: :tags_changed_in_transaction

  @doc "发送前复核原资源和本人邮件授权。"
  defdelegate email_delivery_in_transaction(match_ref, recipient_id),
    to: Subs.EmailAuthorization,
    as: :delivery

  @doc "复核本人原 Match 的连续邮件渠道，调用方另行核对资源与账号授权。"
  defdelegate email_authorization_in_transaction(match_ref, recipient_id),
    to: Subs.EmailAuthorization,
    as: :verify

  @doc "按编辑操作及连续绑定读取本人话题依据，调用方负责同次提及核验。"
  defdelegate edit_subscription_evidence_in_transaction(operation_ref, scope_ref, recipient_id),
    to: Subs.MatchEvents,
    as: :edit_evidence

  @doc "成员授权终止时原子结束本人关系，并返回社区当前人数。"
  defdelegate revoke_private_member_in_transaction(ref, user_id, member_id, operation_ref),
    to: Subs.Persist,
    as: :revoke_member

  @doc "复核原私有成员实例及发生边界。"
  defdelegate verify_membership(match, fact), to: Subs.Membership, as: :verify

  @doc "读取公开 Post 订阅的受控装配状态。"
  defdelegate publication_enabled?(), to: Subs.Config

  @doc "读取本次受控执行是否启用。"
  defdelegate publication_live?(), to: Subs.Config, as: :live?

  @doc "根据原路由登记话题恢复工作。"
  defdelegate register_topic_recovery(registry, recovery, original_routes),
    to: Subs.TopicScan,
    as: :register_recovery

  @doc "在领取事务中恢复原话题匹配的站内投影。"
  defdelegate recover_topic_match_in_transaction(fact, domain, match),
    to: Subs.TopicInbox,
    as: :recover_in_transaction

  @doc "在领取事务中恢复原社区匹配的站内投影。"
  defdelegate recover_publication_match_in_transaction(match, fact, domain),
    to: Subs.MatchEvents,
    as: :recover_in_transaction

  @doc "只在显式隔离测试中开启新命令。"
  defdelegate enabled?(), to: Subs.Config

  @doc "只在联合测试中打开公开 Post 资源扫描。"
  defdelegate resource_enabled?(), to: Subs.Config

  @doc "由 CMS 原引用事务登记原实例与冻结规则域。"
  defdelegate register_reference_in_transaction(edge, instance, selection, actor_id, domain),
    to: Subs.ResourceEvents,
    as: :register_reference

  @doc "按原引用实例登记撤销重查。"
  defdelegate references_removed_in_transaction(ids, operation_ref),
    to: Subs.MatchRechecks,
    as: :references_removed

  @doc "按 P1 原发生复核引用、社区和首发话题订阅。"
  defdelegate reconcile_reference_publication_in_transaction(fact, recipient),
    to: Subs.MatchEvents,
    as: :reference_publication

  @doc "按同一来源操作及绑定核对本人全部引用理由。"
  defdelegate reference_subscription_evidence_in_transaction(
                operation_ref,
                source_scope,
                recipient_id
              ),
              to: Subs.ResourceEvents,
              as: :reference_evidence

  @doc "按本人原引用的来源绑定和发表操作复核两端可见性。"
  defdelegate verify_reference_reads_in_transaction(recipient, anchors),
    to: Subs.ResourceEvents,
    as: :verify_reference_reads

  @doc "按原 Doc 选版和绑定复核同一收件人的全部订阅理由。"
  defdelegate doc_subscription_evidence_in_transaction(snapshot_id, scope_ref, recipient_id),
    to: Subs.ResourceEvents,
    as: :doc_evidence

  @doc "按原 Ticket 活动和绑定复核同一收件人的全部订阅理由。"
  defdelegate ticket_subscription_evidence_in_transaction(
                occurrence_ref,
                scope_ref,
                recipient_id
              ),
              to: Subs.ResourceEvents,
              as: :ticket_evidence

  @doc "按本人原 Doc 发布读取订阅依据。"
  defdelegate verify_doc_reads_in_transaction(recipient, anchors),
    to: Subs.ResourceEvents,
    as: :verify_doc_reads

  @doc "从封存的 Docs Release 登记新发布的文章来源。"
  defdelegate register_doc_resource_in_transaction(release, member, instance, domain, operation),
    to: Subs.ResourceEvents,
    as: :register_doc

  @doc "按发布成员原顺序登记同一社区的订阅扫描。"
  defdelegate register_doc_resources_in_transaction(release, members, domain, operation),
    to: Subs.ResourceEvents,
    as: :register_docs

  @doc "按收件人和原 Ticket 发生复核订阅依据。"
  defdelegate verify_ticket_reads_in_transaction(recipient, anchors),
    to: Subs.ResourceEvents,
    as: :verify_ticket_reads

  @doc "在原 Ticket 活动事务中冻结订阅扫描来源。"
  defdelegate register_ticket_resource_in_transaction(original, instance, operation),
    to: Subs.ResourceEvents,
    as: :register_ticket

  @doc "在 CMS 首次可见事务中冻结原规则域和扫描来源。"
  defdelegate register_post_resource_in_transaction(source, instance, domain),
    to: Subs.ResourceEvents,
    as: :register

  @doc "解答变化事务内冻结原 Activity、绑定、域和行为人。"
  defdelegate register_post_solution_in_transaction(log, instance, domain, actor_id, comment_id),
    to: Subs.ResourceEvents,
    as: :register_solution

  @doc "在站内收件人锁之前按本人原 Match 批量取证。"
  defdelegate verify_post_solutions_in_transaction(recipient_id, match_refs),
    to: Subs.ResourceEvents,
    as: :verify_solutions

  @doc "在只读授权路径按原解答引用批量判断资格与可见性。"
  defdelegate verify_post_solution_reads_in_transaction(recipient_id, anchors),
    to: Subs.ResourceEvents,
    as: :verify_solution_reads

  @doc "按同一收件人的原 Match 批量复核顶层评论，不获取 CMS 写锁。"
  defdelegate verify_post_comment_reads_in_transaction(recipient_id, anchors),
    to: Subs.ResourceEvents,
    as: :verify_comment_reads

  @doc "在评论状态变化事务中登记原范围重查。"
  defdelegate recheck_post_comment_in_transaction(id, scope, operation_ref),
    to: Subs.MatchRechecks,
    as: :comment_changed

  @doc "在真实审核事务内登记按目标分页的原资源复核。"
  defdelegate recheck_post_review_in_transaction(article_id, comment_id, operation_ref),
    to: Subs.MatchRechecks,
    as: :review_changed

  @doc "原评论直接通知核验中合并已有订阅依据。"
  defdelegate resource_evidence_in_transaction(data, meta), to: Subs.ResourceEvents, as: :evidence

  @doc "将原命中的资格结果交给站内统一裁决。"
  defdelegate resource_proof(match, eligibility), to: Subs.ResourceEvents, as: :proof

  @doc "通过本人命令创建、暂停、恢复或取消社区选择。"
  defdelegate update_community(community, actor, command_id, request),
    to: Subs.Commands.UpdateCommunity,
    as: :execute

  @doc "按请求社区读取本人 Post 选项。"
  defdelegate post_choice(article, actor, option), to: Subs.Query

  @doc "按原绑定和修订更新本人 Post 选项。"
  defdelegate update_post(article, actor, command_id, request),
    to: Subs.Commands.UpdatePost,
    as: :execute

  @doc "本人隔离话题选择，按社区及条件修订写入。"
  defdelegate update_topic(site, actor, command_id, request),
    to: Subs.Commands.UpdateTopic,
    as: :execute

  @doc "仅隔离事务中按原首发证据认领一页可证明的话题。"
  defdelegate claim_topic_page_in_transaction(registry, source_id, cursor),
    to: Subs.TopicMatches,
    as: :claim_page

  @doc "从本人变更的隔离重查事件读取有界的原话题交接。"
  defdelegate topic_recheck_page_in_transaction(registry, event_id, cursor),
    to: Subs.TopicMatches,
    as: :recheck_page

  @doc "批量核验原话题站内锚点，分别返回公开访问和原依据资格。"
  defdelegate verify_post_topic_reads_in_transaction(recipient_id, anchors),
    to: Subs.TopicReads,
    as: :verify

  @doc "在隔离事务中复核原话题交接与当前资格。"
  defdelegate verify_topic_in_transaction(registry, event_id), to: Subs.TopicMatches, as: :verify

  @doc "在当前社区 Gate 下读取本人话题。"
  defdelegate current_topics(site, actor), to: Subs.Query

  @doc "在当前 Gate 下读取本人选择。"
  defdelegate current_community(community, actor), to: Subs.Query, as: :current_for_actor

  @doc "读取隔离社区的可用选项和本人状态。"
  defdelegate community_choice(community, actor), to: Subs.Query, as: :choice

  @doc "按本人和可读范围列出社区选择。"
  defdelegate page_own_communities(actor, pagi), to: Subs.Query, as: :page_own

  @doc "按原社区引用提供隔离关系的成员范围。"
  defdelegate community_subscribers(ref), to: Subs.Query, as: :subscribers

  @doc "批量读取本人仍保留的社区关系。"
  defdelegate community_memberships(refs, user_id), to: Subs.Query, as: :memberships

  @doc "按本人 Post 选择命令的 Gate 阶段取得排他域锁。"
  defdelegate lock_post_domain_in_transaction(ref), to: Subs.Persist, as: :lock_post_domain

  @doc "社区创建命令在同一事务内建立域。"
  def initialize_community_in_transaction(ref, post_enabled) do
    if enabled?() do
      Subs.Persist.initialize(ref, post_enabled)
    else
      {:ok, :inactive}
    end
  end

  @doc "仪表盘变更命令在持有域锁时设置模块状态。"
  def update_post_module_in_transaction(ref, operation_ref, update) do
    if enabled?() do
      Subs.Persist.change_module(ref, operation_ref, update)
    else
      {:error, :subs_disabled}
    end
  end

  @doc "隔离任务复查直接提及及同次订阅，使用原来源和原收件人。"
  defdelegate project_isolated_post_direct_in_transaction(root, data, type),
    to: Subs.MatchEvents,
    as: :project_direct_in_transaction

  @doc "连续绑定关闭时，在原事务内登记隔离站内重查。"
  defdelegate recheck_closed_post_bindings_in_transaction(instances, operation_ref),
    to: Subs.MatchRechecks,
    as: :closed_bindings

  @doc "只比较原范围中的生效边界，来源权限由权威方另行校验。"
  defdelegate eligible?(current, fact), to: Subs.Policy

  @doc "在来源事务中按稳定 ref 核验完整域集合。"
  defdelegate boundaries_in_transaction(refs), to: Subs.Query, as: :boundaries

  @doc "锁定给定范围中仍存在的规则域；其余范围不具备规则资格证据。"
  defdelegate available_boundaries_in_transaction(refs), to: Subs.Query, as: :available_boundaries

  @doc "保存经 CMS 原来源和公开准入核验、有域共享锁保护的一页站内 Match。"
  defdelegate claim_post_page_in_transaction(registry, fact, domain, source_id, after_id),
    to: Subs.Persist.Matches,
    as: :claim_post_page
end
