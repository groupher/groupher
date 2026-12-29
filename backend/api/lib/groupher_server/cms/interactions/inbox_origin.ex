defmodule GroupherServer.CMS.Interactions.InboxOrigin do
  @moduledoc """
  在受控通知装配中保存有效互动的原收件人和原逻辑范围。
  移除按原发生验证，禁止以撤销请求的当前社区重建原范围。

      Fact -> InteractionEvent -> 原范围证明 -> 站内通知
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, Messaging, Repo}
  alias Accounts.Model.User
  alias CMS.Interactions.Model.{InteractionEvent, NoticeOrigin}
  alias CMS.Model.BindingInstance
  @doc "仅在原变化事务中登记原发生或不可逆撤销。"
  def capture(event_id) do
    with true <- Repo.in_transaction?(),
         %InteractionEvent{} = event <- Repo.get(InteractionEvent, event_id),
         {:ok, _} <- capture_event(event) do
      {:ok, event_id}
    else
      false -> {:error, :transaction_required}
      nil -> {:error, :interaction_notice_source_missing}
      {:error, _} = error -> error
    end
  end

  defp capture_event(%InteractionEvent{type: type} = event) when type in [:upvote, :collect] do
    record(event)
  end

  defp capture_event(%InteractionEvent{}), do: {:ok, :unrelated}

  defp record(%{identity_ref: actor, author_user_ref: recipient})
       when is_nil(actor) or is_nil(recipient) or actor == recipient do
    {:ok, :no_recipient}
  end

  defp record(%{action: :add} = event) do
    with {:ok, scope} <- scope(event) do
      attrs = %{
        fact_ref: event.fact_ref,
        event_id: event.id,
        operation_ref: event.operation_ref,
        occurred_at: event.occurred_at,
        actor_id: event.identity_ref,
        recipient_id: event.author_user_ref,
        type: event.type,
        target_type: event.target_type,
        stable_target_ref: event.stable_target_ref,
        article_ref: event.article_ref,
        thread: event.article_thread,
        binding_ref: event.binding_ref,
        community_id: event.community_ref,
        scope_type: elem(scope, 0),
        scope_ref: elem(scope, 1)
      }

      Repo.insert(struct!(NoticeOrigin, attrs))
    end
  end

  defp record(%{action: :remove} = event) do
    # Identity erasure takes the account lock before writing origins. Follow
    # the same order and let the Receipt transaction bound a contended wait.
    recipient = lock_recipient(event.author_user_ref)

    case Repo.one(
           from(r in NoticeOrigin, where: r.fact_ref == ^event.fact_ref, lock: "FOR UPDATE")
         ) do
      %NoticeOrigin{erased_at: time} when not is_nil(time) ->
        {:ok, :erased}

      %NoticeOrigin{} = origin ->
        remove_origin(origin, event, recipient)

      nil ->
        {:error, :interaction_notice_origin_unavailable}
    end
  end

  defp lock_recipient(recipient_id) do
    Repo.one(
      from(u in User,
        where: u.id == ^recipient_id,
        lock: "FOR NO KEY UPDATE",
        select: u.id
      )
    )
  end

  defp remove_origin(origin, event, recipient) do
    with true <- same_target?(origin, event) and is_nil(origin.removed_at),
         {:ok, _} <- invalidate_recipient(origin, recipient) do
      origin
      |> Ecto.Changeset.change(removed_at: event.occurred_at, remove_event_id: event.id)
      |> Repo.update()
    else
      false -> {:error, :interaction_notice_identity_conflict}
      {:error, _} = error -> error
    end
  end

  defp invalidate_recipient(%NoticeOrigin{recipient_id: recipient}, recipient)
       when is_integer(recipient) do
    Messaging.invalidate_inbox_access_in_transaction([recipient], DateTime.utc_now())
  end

  defp invalidate_recipient(_origin, _recipient) do
    {:error, :interaction_inbox_recipient_unavailable}
  end

  @doc "原范围关闭时只失效对应互动的原作者。"
  def closed(instances) do
    ids = Enum.map(instances, & &1.id)

    recipients =
      Repo.all(
        from(o in NoticeOrigin,
          where:
            o.scope_type == :binding and o.scope_ref in ^ids and is_nil(o.erased_at) and
              is_nil(o.removed_at),
          distinct: true,
          select: o.recipient_id,
          order_by: o.recipient_id
        )
      )

    invalidate(recipients)
  end

  defp invalidate([]), do: {:ok, :unchanged}

  defp invalidate(recipients) do
    locked =
      Repo.all(
        from(u in User,
          where: u.id in ^recipients,
          order_by: u.id,
          lock: "FOR NO KEY UPDATE SKIP LOCKED",
          select: u.id
        )
      )

    if locked == recipients do
      Messaging.invalidate_inbox_access_in_transaction(recipients, DateTime.utc_now())
    else
      {:error, :interaction_inbox_busy}
    end
  end

  @doc "身份脱离时清除两侧个人引用，原发生保留终局。"
  def erase_identity(user_id, now) do
    Repo.update_all(
      from(o in NoticeOrigin,
        where: o.actor_id == ^user_id or o.recipient_id == ^user_id
      ),
      set: [actor_id: nil, recipient_id: nil, erased_at: now, updated_at: now]
    )

    {:ok, :erased}
  end

  @doc "核对原事实、目标与双方身份。"
  def same_target?(origin, event) do
    origin.fact_ref == event.fact_ref and origin.type == event.type and
      origin.target_type == event.target_type and
      origin.stable_target_ref == event.stable_target_ref and
      origin.article_ref == event.article_ref and origin.thread == event.article_thread and
      origin.actor_id == event.identity_ref and origin.recipient_id == event.author_user_ref
  end

  defp scope(%{type: :collect, binding_ref: nil, community_ref: nil}), do: {:ok, {:shared, 0}}

  defp scope(%{binding_ref: binding, community_ref: community} = event)
       when is_integer(binding) and is_integer(community) do
    query =
      from(i in BindingInstance,
        where:
          i.physical_binding_id == ^binding and i.community_id == ^community and
            i.article_id == ^event.article_ref and is_nil(i.closed_at),
        lock: "FOR SHARE",
        select: i.id
      )

    case Repo.one(query) do
      nil -> {:error, :interaction_notice_scope_unavailable}
      id -> {:ok, {:binding, id}}
    end
  end

  defp scope(_), do: {:error, :interaction_notice_scope_unavailable}
end
