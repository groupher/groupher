defmodule GroupherServer.CMS.Interactions.PostUpvoteDelivery do
  @moduledoc """
  Publishes the derived effects of one committed Post upvote.

  The recipient comes from the accepted vote. Preview and Ticket workers
  rebuild from current facts. Ticket intent and achievement share a transaction
  with the per-event checkpoint, so an interrupted delivery can safely resume.

      Post upvote event -> preview request -> Ticket update and author achievement
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, Repo}
  alias Accounts.Model.User
  alias CMS.Artiment.Matcher
  alias CMS.Interactions.MemberPreviews
  alias CMS.Interactions.MemberPreviews.Projection
  alias CMS.Model.Article
  alias CMS.Outbox.Event

  @doc "Requests current projections and applies the historical achievement exactly once."
  def project(%Event{
        event: type,
        id: event_id,
        operation_ref: operation_ref,
        resource_type: "article",
        resource_id: post_id,
        data: %{"author_user_id" => author, "actor_id" => actor, "operation" => op}
      })
      when is_integer(author) and is_integer(actor) and
             {type, op} in [
               {"interaction.post_upvote_added", "add"},
               {"interaction.post_upvote_removed", "remove"}
             ] do
    post = %Article{id: post_id, thread: :post}

    with {:ok, _} <- checkpoint(event_id, :preview_requested_at, fn -> request_preview(post) end) do
      checkpoint(event_id, :projections_applied_at, fn ->
        with {:ok, _} <-
               CMS.Tickets.InteractionIntents.source_changed(
                 post,
                 actor,
                 operation_ref,
                 Integer.to_string(actor)
               ),
             {:ok, _} <- credit_author(op, author) do
          {:ok, :applied}
        end
      end)
    end
  end

  defp credit_author("add", id), do: Accounts.achievements_achieve(%User{id: id}, :inc, :upvote)
  defp credit_author("remove", _id), do: {:ok, :pass}

  # Each checkpoint is committed with the work it covers. The preview transaction
  # releases the reaction row before the Ticket wakeup or author lock is acquired.
  defp checkpoint(id, column, apply_effects) do
    Repo.transact(fn ->
      pending = from(e in Event, where: e.id == ^id and is_nil(field(e, ^column)))

      case Repo.update_all(pending, set: [{column, DateTime.utc_now(:second)}]) do
        {1, _} -> apply_effects.()
        {0, _} -> {:ok, :already_applied}
      end
    end)
  end

  defp request_preview(post) do
    with {:ok, info} <- Matcher.match_interaction(post) do
      key = Projection.key(info, post.id, :upvote)

      case Projection.lock(key) do
        nil -> {:ok, :target_gone}
        %{id: _} -> MemberPreviews.request(info, post.id, :upvote)
      end
    end
  end

  @doc "Resolves the original community for delivery while the Post is still public there."
  def notification_context(%Event{
        resource_id: id,
        data: %{"actor_id" => actor, "community_id" => community}
      }) do
    scope = CMS.Gate.scope(Article, nil, :read, CMS.Gate.Context.Scope.Article.public(:post))

    query =
      from([post, gate_article_binding: b, gate_community: c, gate_article_public: head] in scope,
        join: author in assoc(post, :author),
        join: user in User,
        on: user.id == ^actor,
        left_join: dashboard in assoc(c, :dashboard),
        where: post.id == ^id and b.community_id == ^community,
        select: {post, c, dashboard, user, author.user_id, head.title}
      )

    case Repo.one(query) do
      {post, community, dashboard, actor, author_id, title} ->
        post = %{
          post
          | community: %{community | dashboard: dashboard},
            author: %CMS.Model.Author{user_id: author_id},
            title: title
        }

        {:ok, {post, actor}}

      nil ->
        {:ok, :unavailable}
    end
  end
end
