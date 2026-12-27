defmodule GroupherServer.CMS.Interactions.Events do
  @moduledoc """
  在互动命令事务内登记有效变化的可靠源事件，保存受理时的绑定、作者与事实身份。

      Gate -> Fact -> InteractionEvent -> Receipt
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, Repo}
  alias Accounts.Model.User
  alias CMS.Interactions.{ErrorCat, InboxOrigin, Model.InteractionEvent}
  alias CMS.Model.{Article, ArticleBinding, Comment, Community}

  @doc "Ticket 读取检查源交接和失败，使用实际来源身份。"
  def pending_ticket_changes do
    from(e in InteractionEvent,
      left_join: t in CMS.Interactions.Model.ConsumerTodo,
      on: t.event_id == e.id and t.consumer == "ticket",
      left_join: source in CMS.Tickets.Model.InteractionSource,
      on:
        (e.target_type == :comment and type(source.comment_id, :string) == e.stable_target_ref) or
          (e.target_type == :article and source.article_id == e.article_ref),
      where:
        e.type in [:upvote, :emotion] and
          (e.target_type == :comment or e.article_thread == "post" or not is_nil(source.id)),
      where: e.wakeup_pending or t.status in [:pending, :claimed, :failed],
      select: %{
        resource_id:
          fragment(
            "CASE WHEN ? = 'comment' THEN ?::text ELSE ? END",
            e.target_type,
            source.id,
            e.stable_target_ref
          ),
        status:
          type(
            fragment("CASE WHEN ? = 'failed' THEN 'failed' ELSE 'pending' END", t.status),
            :string
          )
      }
    )
  end

  @doc "在认领新命令后、变更 Fact 前检查本节点写入保护。"
  def admit_write do
    if Application.get_env(:groupher_server, :interaction_write_protected, false) do
      {:error, ErrorCat.interaction_write_overloaded()}
    else
      {:ok, :admitted}
    end
  end

  @doc "仅有效 Fact 变化登记事件，原始无变化保持原命令结果。"
  def record_change(_target, _actor, _type, _emotion, _action, nil, _operation_ref) do
    {:ok, :unchanged}
  end

  def record_change(target, %User{id: actor_id}, type, emotion, action, fact_id, operation_ref)
      when action in [:add, :remove] and is_integer(fact_id) do
    with {:ok, source, target_type, thread} <- source(target, type),
         {:ok, _id} <-
           insert_event(
             source,
             target_type,
             to_string(target.id),
             thread,
             actor_id,
             type,
             emotion,
             action,
             fact_id,
             operation_ref
           ) do
      {:ok, :changed}
    end
  end

  defp source(%Article{id: id, thread: thread, community: %Community{id: community_id}}, _type) do
    query =
      from(a in Article,
        join: author in assoc(a, :author),
        join: recipient in User,
        on: recipient.id == author.user_id,
        join: binding in ArticleBinding,
        on: binding.article_id == a.id,
        where: a.id == ^id and binding.community_id == ^community_id,
        lock: fragment("FOR KEY SHARE OF ?", recipient),
        select: %{
          article_ref: a.id,
          binding_ref: binding.id,
          community_ref: binding.community_id,
          author_user_ref:
            fragment(
              "CASE WHEN ? IS NULL THEN ? ELSE NULL END",
              recipient.interaction_detached_at,
              recipient.id
            )
        }
      )

    {:ok, query, "article", Atom.to_string(thread)}
  end

  defp source(%Article{id: id, thread: thread}, :collect) do
    query =
      from(a in Article,
        join: author in assoc(a, :author),
        join: recipient in User,
        on: recipient.id == author.user_id,
        where: a.id == ^id,
        lock: fragment("FOR KEY SHARE OF ?", recipient),
        select: %{
          article_ref: a.id,
          binding_ref: type(^nil, :integer),
          community_ref: type(^nil, :integer),
          author_user_ref:
            fragment(
              "CASE WHEN ? IS NULL THEN ? ELSE NULL END",
              recipient.interaction_detached_at,
              recipient.id
            )
        }
      )

    {:ok, query, "article", Atom.to_string(thread)}
  end

  defp source(
         %Comment{
           id: id,
           article_id: article_id,
           thread: thread,
           request_community_id: community_id
         },
         _type
       )
       when is_integer(community_id) do
    query =
      from(c in Comment,
        join: recipient in User,
        on: recipient.id == c.author_id,
        join: binding in ArticleBinding,
        on: binding.article_id == c.article_id,
        where:
          c.id == ^id and c.article_id == ^article_id and binding.community_id == ^community_id,
        lock: fragment("FOR KEY SHARE OF ?", recipient),
        select: %{
          article_ref: c.article_id,
          binding_ref: binding.id,
          community_ref: binding.community_id,
          author_user_ref:
            fragment(
              "CASE WHEN ? IS NULL THEN ? ELSE NULL END",
              recipient.interaction_detached_at,
              recipient.id
            )
        }
      )

    {:ok, query, "comment", Atom.to_string(thread)}
  end

  defp source(_target, _type), do: {:error, :interaction_event_binding_missing}

  defp insert_event(
         source,
         target_type,
         target_ref,
         thread,
         actor_id,
         type,
         emotion,
         action,
         fact_id,
         operation_ref
       ) do
    occurred_at = DateTime.utc_now(:second)
    # Time-local keys improve B-tree insertion locality. Dispatch still uses
    # the durable pending flag, never an ID watermark.
    event_id = Ecto.UUID.generate(version: 7, precision: :monotonic)
    type = Atom.to_string(type)
    action = Atom.to_string(action)
    fact_ref = "#{target_type}_#{type}/#{fact_id}"
    suboperation_ref = "#{target_type}/#{target_ref}/#{type}/#{emotion}/#{action}/#{fact_ref}"

    query =
      from(s in source,
        select_merge: %{
          id: type(^event_id, Ecto.UUID),
          operation_ref: type(^operation_ref, Ecto.UUID),
          suboperation_ref: type(^suboperation_ref, :string),
          target_type: type(^target_type, :string),
          stable_target_ref: type(^target_ref, :string),
          article_thread: type(^thread, :string),
          type: type(^type, :string),
          emotion: type(^emotion, :string),
          action: type(^action, :string),
          fact_ref: type(^fact_ref, :string),
          identity_ref: type(^actor_id, :integer),
          rule_version: 1,
          occurred_at: type(^occurred_at, :utc_datetime),
          payload_version: 1,
          wakeup_pending: true,
          available_at: type(^occurred_at, :utc_datetime),
          inserted_at: type(^occurred_at, :utc_datetime),
          updated_at: type(^occurred_at, :utc_datetime)
        }
      )

    case Repo.insert_all(InteractionEvent, query) do
      {1, _} ->
        if InboxOrigin.enabled?() do
          with {:ok, _} <- InboxOrigin.record_in_transaction(event_id), do: {:ok, event_id}
        else
          {:ok, event_id}
        end

      {0, _} ->
        {:error, :interaction_event_binding_missing}
    end
  end
end
