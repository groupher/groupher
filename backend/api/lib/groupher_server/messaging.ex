defmodule GroupherServer.Messaging do
  @moduledoc """
  Public messaging boundary for mentions, notifications, and inbox state.

  It routes domain events to the appropriate message store and exposes the
  viewer-facing read/mark-read operations without leaking storage modules.

  Business position:

      Application caller
        -> Messaging
        -> domain / infrastructure boundary
  """

  alias GroupherServer.Messaging
  alias Messaging.{Commands, Inbox, Mentions, Notifications, NotificationStore, Notify}

  @doc """
  仅隔离装配在互动消费者事务内投影已核验的原发生。

  ## Examples

      Messaging.deliver_isolated_interactions_in_transaction(verified_rows)
  """
  defdelegate deliver_isolated_interactions_in_transaction(rows),
    to: Messaging.InteractionInbox,
    as: :deliver_in_transaction

  @doc """
  在原来源回读事务中同步一次已核实的文章编辑站内依据。

  ## Examples

      Messaging.reconcile_article_edit_mention_in_transaction(verified_edit_fact)
  """
  defdelegate reconcile_article_edit_mention_in_transaction(fact),
    to: Messaging.EditInbox,
    as: :reconcile_in_transaction

  @doc """
  在原业务事务内终止已核验的整条文章选版发生，保留原操作对应的快照、绑定和收件人。

  ## Examples

      Messaging.withdraw_article_edit_mention_in_transaction(%{
        recipient_id: recipient_id,
        actor_id: actor_id,
        scope: {:binding, scope_ref},
        target_ref: article_id,
        occurred_at: occurred_at,
        source: {:edit, snapshot_id, %{}},
        proof: :confirmed
      })
  """
  def withdraw_article_edit_mention_in_transaction(fact) do
    NotificationStore.withdraw(%{fact | proof: :withdrawn})
  end

  @doc """
  按 CMS 已核实的原评论、回复或编辑发生更新展示。

  ## Examples

      Messaging.reconcile_comment_notice_in_transaction(confirmed_fact)
  """
  def reconcile_comment_notice_in_transaction(%{proof: :withdrawn} = fact) do
    NotificationStore.withdraw(fact)
  end

  def reconcile_comment_notice_in_transaction(%{proof: :hidden} = fact) do
    NotificationStore.visibility(fact)
  end

  def reconcile_comment_notice_in_transaction(%{proof: :confirmed} = fact) do
    NotificationStore.reconcile(fact)
  end

  @doc """
  在已核验的隔离事务内交接实际解答变化及原 Match 的站内依据。

  ## Examples

      Messaging.record_solution_notice_in_transaction(%{
        recipient_id: match.recipient_id,
        match_ref: match.match_ref,
        actor_id: actor.id,
        scope: {:binding, match.scope_ref},
        target_ref: match.target_ref,
        occurred_at: match.occurred_at,
        source: {:resource_change, match.resource_occurrence, %{}},
        proof: :subscription_withdrawn
      })
  """
  defdelegate record_solution_notice_in_transaction(fact), to: NotificationStore

  @doc """
  评论原事务批量冻结直接站内设置。

  ## Examples

      Messaging.comment_channels_in_transaction([recipient.id])
  """
  defdelegate comment_channels_in_transaction(ids), to: Messaging.DirectPreferences

  @doc """
  在原评论权限核验事务中复核已登记的站内设置。

  ## Examples

      Messaging.comment_channel_in_transaction(event.payload)
  """
  defdelegate comment_channel_in_transaction(data), to: Messaging.DirectPreferences

  @doc """
  收件人锁内复核已确认评论历史的原站内偏好。

  ## Examples

      Messaging.comment_history_in_transaction(recipient.id, original_sources)
  """
  defdelegate comment_history_in_transaction(recipient, sources), to: Messaging.DirectPreferences

  @doc """
  按原请求来源和锁内授权消费一个收件人的事实。

  ## Examples

      Messaging.record_request_fact_in_transaction(fact, :current)
  """
  defdelegate record_request_fact_in_transaction(fact, state), to: Messaging.NotificationAccess

  @doc """
  隔离联验中按已核准的原 Post、直接渠道与订阅证据统一归因。

  ## Examples

      Messaging.reconcile_isolated_post_in_transaction(fact, recipient, direct, subscriptions)
  """
  defdelegate reconcile_isolated_post_in_transaction(fact, recipient, direct, subscriptions),
    to: Messaging.PostInbox,
    as: :reconcile_in_transaction

  @doc """
  隔离任务确认原逻辑范围终止后，撤销整个 Post 发生。

  ## Examples

      Messaging.withdraw_isolated_post_in_transaction(fact, recipient)
  """
  defdelegate withdraw_isolated_post_in_transaction(fact, recipient),
    to: Messaging.PostInbox,
    as: :withdraw_in_transaction

  @doc """
  按已核实的 Ticket 业务发生写入或终止单条站内展示。

  ## Examples

      Messaging.record_ticket_notice_in_transaction(confirmed_ticket)
  """
  defdelegate record_ticket_notice_in_transaction(fact), to: NotificationStore

  @doc """
  在原事务内按 Ticket 活动、绑定和收件人合并角色和订阅证据。

  ## Examples

      {:ok, matches} =
        Subs.ticket_subscription_evidence_in_transaction(occurrence, scope_ref, recipient_id)

      Messaging.reconcile_ticket_in_transaction(confirmed_ticket, matches)
  """
  defdelegate reconcile_ticket_in_transaction(fact, evidence), to: NotificationStore

  @doc """
  读取本人直接提及与评论回复的站内偏好。

  ## Examples

      {:ok, %{enabled: enabled, generation: generation}} = Messaging.direct_preferences(actor)
  """
  defdelegate direct_preferences(actor), to: Messaging.DirectPreferences, as: :current

  @doc """
  受信本人设置直接提及站内偏好。

  ## Examples

      Messaging.update_direct_preferences(actor, command_id, %{enabled: true, generation: 0})
  """
  defdelegate update_direct_preferences(actor, command_id, params),
    to: Commands.UpdateDirectPreferences,
    as: :execute

  @doc """
  首发事务冻结原提及的站内渠道证明。

  ## Examples

      Messaging.capture_direct_mention_proofs_in_transaction(fact, receipts)
  """
  defdelegate capture_direct_mention_proofs_in_transaction(fact, receipts),
    to: Messaging.DirectPreferences,
    as: :capture_in_transaction

  @doc """
  批量验证原提及站内资格。

  ## Examples

      Messaging.direct_mention_evidence_in_transaction([{fact, receipt}])
  """
  defdelegate direct_mention_evidence_in_transaction(pairs),
    to: Messaging.DirectPreferences,
    as: :evidence_in_transaction

  @doc """
  检查同一 Post 首发的已确认提及历史。

  ## Examples

      Messaging.confirmed_default_post_mention?(fact, recipient_id)
  """
  defdelegate confirmed_default_post_mention?(fact, recipient),
    to: Messaging.PostInbox,
    as: :confirmed_default?

  @doc """
  按原证更新默认 Post 首发的直接提及。

  ## Examples

      Messaging.reconcile_default_post_mention_in_transaction(fact, recipient_id, receipts, evidence)
  """
  defdelegate reconcile_default_post_mention_in_transaction(fact, recipient, groups, evidence),
    to: Messaging.PostInbox,
    as: :reconcile_default_in_transaction

  @doc """
  仅在隔离发布事务内投影已由来源核验的 Post 站内订阅事实。

  ## Examples

      Messaging.reconcile_isolated_post_subscription_in_transaction(verified_fact)
  """
  defdelegate reconcile_isolated_post_subscription_in_transaction(fact), to: NotificationStore

  @doc """
  隔离事务内仅撤销原 Match 对应的站内依据。

  ## Examples

      Messaging.withdraw_isolated_post_subscription_in_transaction(verified_fact, match_ref)
  """
  defdelegate withdraw_isolated_post_subscription_in_transaction(fact, match_ref),
    to: NotificationStore

  @doc """
  在原调用方事务内认领已核准的关注事实。调用方先按账户 ID 升序锁定双方，
  核实原关系、创建与删除证据，再传入原创建事件的稳定载荷。

  ## Examples

      Messaging.record_follow_fact_in_transaction(confirmed_fact, original_payload)
  """
  defdelegate record_follow_fact_in_transaction(fact, original), to: NotificationStore

  @doc """
  在原关系写事务内区分新增水位与撤销失效。

  ## Examples

      Messaging.follow_access_changed_in_transaction(:user_unfollowed, cancellation.payload)
  """
  defdelegate follow_access_changed_in_transaction(type, payload),
    to: Messaging.NotificationAccess,
    as: :changed_in_transaction

  @doc """
  调用方持有原请求收件人锁时，在生命周期事务内使旧扫描和阅读引用失效。

  ## Examples

      Messaging.invalidate_inbox_access_in_transaction([original_recipient_id], DateTime.utc_now())
  """
  defdelegate invalidate_inbox_access_in_transaction(recipients, now),
    to: Messaging.NotificationScan,
    as: :invalidate_access_in_transaction

  @doc """
  在本人锁内复验单条展示的当前授权。

  ## Examples

      Messaging.inbox_detail(recipient.id, display_id)
  """
  defdelegate inbox_detail(recipient, id), to: Messaging.InboxDetail, as: :read

  @doc """
  按分类读取本人授权的展示及续查游标。

  ## Examples

      Messaging.inbox_page(viewer.id, :notification, 10, nil)
  """
  defdelegate inbox_page(recipient, stream, first, cursor), to: Messaging.ViewerInbox, as: :page

  @doc """
  核对当前授权并读取本人未读摘要。

  ## Examples

      Messaging.inbox_summary(viewer.id)
  """
  defdelegate inbox_summary(recipient), to: Messaging.ViewerInbox, as: :summary

  @doc """
  确认本人仍有效的原阅读引用。

  ## Examples

      Messaging.confirm_inbox(viewer.id, entry.read_ref)
  """
  defdelegate confirm_inbox(recipient, reference), to: Messaging.ViewerInbox, as: :confirm

  @doc """
  按原操作编号续作本人分类的冻结标读任务。

  ## Examples

      Messaging.confirm_all_inbox(viewer.id, :notification, operation_ref)
  """
  defdelegate confirm_all_inbox(recipient, stream, operation), to: Messaging.ViewerInbox, as: :all

  @doc """
  Stores mention messages derived from an artiment and its parsed mentions.

  ## Examples

      Messaging.send_mention(comment, mentions, user)
  """
  def send_mention(artiment, mentions, from_user) do
    Commands.SendMention.run(artiment, mentions, from_user)
  end

  @doc """
  Records mention mailbox rows within the caller's transaction; invalidate after commit.

  ## Examples

      Messaging.record_mention_in_transaction(comment, mentions, author)
  """
  def record_mention_in_transaction(artiment, mentions, from_user) do
    Commands.SendMention.record_in_transaction(artiment, mentions, from_user)
  end

  @doc """
  Stores a grouped activity notification for its recipient.

  ## Examples

      Messaging.send_notice(notification_attrs, user)
  """
  def send_notice(attrs, from_user), do: Commands.SendNotice.run(attrs, from_user)

  @doc """
  Revokes a previously stored activity notification matching the supplied facts.

  ## Examples

      Messaging.revoke_notice(notification_attrs, user)
  """
  def revoke_notice(attrs, from_user), do: Commands.RevokeNotice.run(attrs, from_user)

  @doc """
  在调用者事务中登记通知，返回结果及需合并更新邮箱的收件人。

  ## Examples

      Messaging.record_notice_in_transaction(notification_attrs, user)
  """
  def record_notice_in_transaction(attrs, from_user) do
    Commands.SendNotice.record_in_transaction(attrs, from_user)
  end

  @doc """
  同事务登记同一分组通知的可靠成员集合，返回需更新邮箱的收件人。

  ## Examples

      Messaging.record_notice_group_in_transaction(notification_attrs, deliveries)
  """
  def record_notice_group_in_transaction(attrs, deliveries) do
    Commands.SendNotice.record_group_in_transaction(attrs, deliveries)
  end

  @doc """
  在调用者事务中撤销通知成员，返回结果及需合并更新邮箱的收件人。

  ## Examples

      Messaging.revoke_notice_in_transaction(notification_attrs, user)
  """
  def revoke_notice_in_transaction(attrs, from_user) do
    Commands.RevokeNotice.record_in_transaction(attrs, from_user)
  end

  @doc """
  在身份脱离事务内移除已投递互动通知成员，返回需同步邮箱的收件人。

  ## Examples

      Messaging.detach_interaction_actor(user)
  """
  def detach_interaction_actor(actor) do
    with {:ok, recipients} <- Messaging.Notices.Persist.detach_interaction_actor(actor),
         {:ok, _} <- NotificationStore.detach_actor_in_transaction(actor) do
      {:ok, recipients}
    end
  end

  @doc """
  Returns the current user's paged direct-mention inbox.

  ## Examples

      Messaging.page_mentions(user, %{}, %GroupherServer.Pagi.Params.Offset{page: 1, size: 20})
  """
  def page_mentions(user, filter, pagi), do: Mentions.Query.paged(user, filter, pagi)

  @doc """
  Returns the current user's paged activity-notification inbox.

  ## Examples

      Messaging.page_notifications(user, %{}, %GroupherServer.Pagi.Params.Offset{page: 1, size: 20})
  """
  def page_notifications(user, filter, pagi), do: Notifications.Query.paged(user, filter, pagi)

  @doc """
  Returns the unread count for one inbox message type and user.

  ## Examples

      Messaging.unread_count(:mention, user.id)
  """
  def unread_count(type, user_id), do: Inbox.unread_count(type, user_id)

  @doc """
  Returns unread counts grouped by user ID for one inbox message type.

  Users without unread rows are omitted; callers that need a complete user set
  should supply their own zero defaults.

  ## Examples

      Messaging.unread_counts(:notification, [user.id, another_user.id])
  """
  def unread_counts(type, user_ids), do: Inbox.unread_counts(type, user_ids)

  @doc """
  Marks selected inbox rows as read for the current user.

  ## Examples

      Messaging.mark_messages_read(:mention, message_ids, user)
  """
  def mark_messages_read(type, ids, user), do: Inbox.mark_read(type, ids, user)

  @doc """
  Marks every inbox row of a message type as read for the current user.

  ## Examples

      Messaging.mark_all_messages_read(:notification, user)
  """
  def mark_all_messages_read(type, user), do: Inbox.mark_read_all(type, user)

  @doc """
  Returns a paged inbox using the requested message-type adapter.

  ## Examples

      Messaging.page_messages(:mention, user, %{}, %GroupherServer.Pagi.Params.Offset{page: 1, size: 20})
  """
  def page_messages(type, user, filter, pagi), do: Inbox.paged_messages(type, user, filter, pagi)

  @doc """
  Dispatches a messaging event through the bounded notification side-effect adapter.

  ## Examples

      Messaging.notify(:comment_created, %{comment_id: comment.id})
  """
  def notify(event, payload), do: Notify.dispatch(event, payload)

  @doc """
  读取本人邮箱验证与邮件选择。

  ## Examples

      Messaging.email_preferences(user.id)
  """
  def email_preferences(id), do: Messaging.DeliveryRoute.preferences(id)

  @doc """
  向当前账号邮箱签发一次性验证挑战。

  ## Examples

      Messaging.request_email_verification(user.id)
  """
  def request_email_verification(id), do: Messaging.DeliveryRoute.request_verification(id)

  @doc """
  确认本人当前邮箱的验证挑战。

  ## Examples

      Messaging.confirm_email_verification(user.id, token)
  """
  def confirm_email_verification(id, token) do
    Messaging.DeliveryRoute.confirm_verification(id, token)
  end

  @doc """
  按本人当前修订更新邮件偏好。

  ## Examples

      Messaging.update_email_preferences(user.id, true, revision)
  """
  def update_email_preferences(id, enabled, revision) do
    Messaging.DeliveryRoute.set_enabled(id, enabled, revision)
  end

  @doc """
  随原发生冻结邮件授权，首次拒绝也保留。

  ## Examples

      Messaging.freeze_email_source_in_transaction(user.id, {:mention, instance_id, scope_ref})
  """
  defdelegate freeze_email_source_in_transaction(recipient, source_key),
    to: Messaging.EmailQueue,
    as: :freeze_in_transaction

  @doc """
  复核原发生与当前邮件代次。

  ## Examples

      Messaging.email_source_channel_in_transaction(user.id, {:mention, instance_id, scope_ref})
  """
  defdelegate email_source_channel_in_transaction(recipient, source_key),
    to: Messaging.EmailQueue,
    as: :channel_in_transaction
end
