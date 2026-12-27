defmodule GroupherServer.CMS.Tickets.Effects do
  @moduledoc """
  Public boundary for Ticket cache and notification effects.

  Ticket Commands persist effect intents within their transaction. Internal
  cache and notification modules own payload construction and delivery.

      Ticket Command -> Tickets.Effects -> Outbox / Messaging adapter
  """

  alias GroupherServer.CMS
  alias CMS.Tickets.Effects.{Cache, Notifications}

  @doc """
  Records Ticket and linked Post cache tags in the caller transaction.

  ## Examples

      Effects.projection_changed(community, ticket_state, binding, [17], operation_ref)
  """
  def projection_changed(community, state, binding, post_inner_ids, operation_ref) do
    with {:ok, cache_intents} <-
           Cache.projection_changed(community, state, binding, post_inner_ids, operation_ref),
         {:ok, _} <-
           CMS.Tickets.InteractionIntents.ticket_changed(
             community,
             state.article_id,
             operation_ref
           ) do
      {:ok, cache_intents}
    end
  end

  @doc """
  Purges cache tags for Ticket projections affected by a Post stats change.

  ## Examples

      Effects.purge_post_cache(post_id)
  """
  defdelegate purge_post_cache(post_id), to: Cache, as: :purge_post

  @doc "清除评论直接来源关联的 Ticket 缓存。"
  defdelegate purge_comment_cache(comment_id), to: Cache, as: :purge_comment

  @doc """
  Records an eligible Ticket Activity notification in the caller transaction.

  ## Examples

      Effects.enqueue_activity(community, ticket_state, activity, actor, command_id)
  """
  defdelegate enqueue_activity(community, state, activity, actor, command_id),
    to: Notifications

  @doc """
  Records an eligible public Ticket update notification in the caller transaction.

  ## Examples

      Effects.enqueue_update(community, ticket_state, update, actor, command_id)
  """
  defdelegate enqueue_update(community, state, update, actor, command_id), to: Notifications

  @doc """
  Delivers one Ticket notification Outbox event.

  ## Examples

      Effects.deliver_notification(event)
  """
  defdelegate deliver_notification(event), to: Notifications, as: :deliver
end
