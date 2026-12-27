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
  alias CMS.Outbox.InteractionProtocol

  @test_build Application.compile_env(:groupher_server, :env) == :test
  @release_build Application.compile_env(:groupher_server, :env) == :prod

  @doc "区分正式受控装配、测试夹具和旧通知路径。"
  if @release_build do
    def mode, do: {:ok, :legacy}
  else
    def mode do
      if Application.get_env(:groupher_server, :interaction_inbox_live, false) == true do
        with {:ok, _} <- InteractionProtocol.registry(), do: {:ok, :live}
      else
        fixture_mode()
      end
    end

    defp fixture_mode do
      if @test_build and Application.get_env(:groupher_server, :interaction_inbox_joint, false) do
        {:ok, :isolated}
      else
        {:ok, :legacy}
      end
    end
  end

  @doc "是否启用以原事实交接的互动通知合同。"
  def enabled?, do: mode() in [{:ok, :live}, {:ok, :isolated}]

  @doc "新事件走唯一拥有该通知的路径。错误装配使原事务回滚。"
  def capture(event_id) do
    case mode() do
      {:ok, :legacy} ->
        {:ok, event_id}

      {:ok, _} ->
        with {:ok, _} <- record_in_transaction(event_id), do: {:ok, event_id}

      {:error, _} = error ->
        error
    end
  end

  @doc "仅在原变化事务中登记原发生或不可逆撤销。"
  def record_in_transaction(event_id) do
    if enabled?() and Repo.in_transaction?() do
      case Repo.get(InteractionEvent, event_id) do
        %InteractionEvent{type: type} = event when type in [:upvote, :collect] ->
          record(event)

        %InteractionEvent{} ->
          {:ok, :unrelated}

        nil ->
          {:error, :interaction_notice_source_missing}
      end
    else
      {:error, :interaction_inbox_disabled}
    end
  end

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
    case Repo.one(
           from(r in NoticeOrigin, where: r.fact_ref == ^event.fact_ref, lock: "FOR UPDATE")
         ) do
      %NoticeOrigin{erased_at: time} when not is_nil(time) ->
        {:ok, :erased}

      %NoticeOrigin{} = origin ->
        with true <- same_target?(origin, event),
             true <- is_nil(origin.removed_at),
             {:ok, _} <- invalidate([origin.recipient_id]) do
          origin
          |> Ecto.Changeset.change(removed_at: event.occurred_at, remove_event_id: event.id)
          |> Repo.update()
        else
          _ -> {:error, :interaction_notice_identity_conflict}
        end

      nil ->
        {:error, :interaction_notice_origin_unavailable}
    end
  end

  @doc "原范围关闭时只失效对应互动的原作者。"
  def closed(instances) do
    if enabled?() do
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
    else
      {:ok, :disabled}
    end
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
    if enabled?() do
      Repo.update_all(
        from(o in NoticeOrigin,
          where: o.actor_id == ^user_id or o.recipient_id == ^user_id
        ),
        set: [actor_id: nil, recipient_id: nil, erased_at: now, updated_at: now]
      )
    end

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
