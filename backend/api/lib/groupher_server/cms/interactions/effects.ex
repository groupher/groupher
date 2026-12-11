defmodule GroupherServer.CMS.Interactions.Effects do
  @moduledoc """
  Owns in-transaction effects emitted by Interaction commands.

  The caller owns the surrounding
  `CMS.Command` transaction; the shared Interaction outbox worker owns
  post-commit delivery. Recovery and delivery share current target and actor checks.

      Interaction Command
        -> Interactions.Effects
        -> CMS.Outbox
        -> Interaction cleanup worker
  """

  import Ecto.Query

  alias GroupherServer.{Accounts, CMS, Repo}
  alias Accounts.Model.User
  alias CMS.Interactions.{Config, ErrorCat}
  alias CMS.Model.{Article, Comment, Community}
  alias CMS.Outbox.DedupeKey

  @post_upvote_events ["interaction.post_upvote_added", "interaction.post_upvote_removed"]

  @doc "Lists accepted Post votes whose preview and Ticket intents are still pending."
  def pending_post_upvotes do
    from(e in CMS.Outbox.Event,
      where: e.event in @post_upvote_events and is_nil(e.projections_applied_at)
    )
  end

  @doc "Records one Article or Comment upvote change in the caller transaction."
  def upvote_changed(resource, actor, operation, operation_ref) do
    record("interaction.upvote_changed", resource, actor, operation, nil, operation_ref)
  end

  @doc "Appends a committed Post vote with its recipient at the instant of the vote."
  def post_upvote_changed(
        %Article{thread: :post, id: id, community: %Community{id: community_id}},
        %User{id: actor_id},
        author_user_id,
        operation,
        operation_ref
      )
      when is_binary(id) and is_integer(community_id) and is_integer(actor_id) and
             is_integer(author_user_id) and is_binary(operation_ref) and
             operation in [:add, :remove] do
    event =
      if operation == :add,
        do: "interaction.post_upvote_added",
        else: "interaction.post_upvote_removed"

    case CMS.Outbox.send(%{
           event: event,
           worker: GroupherServer.Jobs.CMSOutboxInteraction,
           resource_type: "article",
           resource_id: id,
           operation_ref: operation_ref,
           dedupe_key: DedupeKey.encode([operation_ref, event]),
           data: %{
             actor_id: actor_id,
             community_id: community_id,
             author_user_id: author_user_id,
             origin_key: DedupeKey.encode([actor_id, community_id, author_user_id]),
             operation: operation
           }
         }) do
      {:ok, _event} -> {:ok, :pass}
      {:error, _} = error -> error
    end
  end

  def post_upvote_changed(_, _, _, _, _), do: {:error, :interaction_effect_identity_required}

  @doc "Records one Article or Comment emotion change in the caller transaction."
  def emotion_changed(resource, actor, operation, emotion, operation_ref) do
    vocabulary =
      case resource do
        %Article{} -> Config.emotions() -- [:upvote, :collect]
        %Comment{} -> Config.comment_emotions()
        _ -> []
      end

    if emotion in vocabulary do
      record("interaction.emotion_changed", resource, actor, operation, emotion, operation_ref)
    else
      {:error, :interaction_effect_identity_required}
    end
  end

  @doc "Records one Article collection change in the caller transaction."
  def collect_changed(%Article{} = article, actor, operation, operation_ref) do
    record("interaction.collect_changed", article, actor, operation, nil, operation_ref)
  end

  def collect_changed(_resource, _actor, _operation, _operation_ref) do
    {:error, :interaction_effect_identity_required}
  end

  defp record(event, resource, %User{id: actor_id}, operation, emotion, operation_ref)
       when is_integer(actor_id) and operation in [:add, :remove] and is_binary(operation_ref) do
    with {:ok, resource_type, resource_id, community_id} <- target(resource),
         {:ok, :pass} <- feedback_change(event, resource, actor_id, operation_ref) do
      data = %{actor_id: actor_id, operation: operation, community_id: community_id}
      data = if is_nil(emotion), do: data, else: Map.put(data, :emotion, emotion)

      CMS.Outbox.send(%{
        event: event,
        worker: GroupherServer.Jobs.CMSOutboxInteraction,
        resource_type: resource_type,
        resource_id: resource_id,
        operation_ref: operation_ref,
        dedupe_key:
          DedupeKey.encode([
            operation_ref,
            event,
            resource_type,
            resource_id,
            actor_id,
            operation,
            emotion,
            community_id
          ]),
        data: data
      })
      |> case do
        {:ok, _event} -> {:ok, :pass}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  defp record(_event, _resource, _actor, _operation, _emotion, _operation_ref) do
    {:error, :interaction_effect_identity_required}
  end

  defp feedback_change("interaction.collect_changed", _resource, _actor, _operation_ref) do
    {:ok, :pass}
  end

  defp feedback_change(_event, resource, actor, operation_ref) do
    CMS.Tickets.InteractionIntents.source_changed(resource, actor, operation_ref)
  end

  defp target(%{__struct__: Article, id: id, community: %Community{id: community_id}})
       when is_binary(id) do
    {:ok, "article", id, community_id}
  end

  defp target(%Article{id: id}) when is_binary(id), do: {:ok, "article", id, nil}

  defp target(%Comment{id: id} = comment) when is_integer(id) do
    with {:ok, community} <- CMS.Comments.RequestCommunity.resolve(comment) do
      {:ok, "comment", id, community.id}
    end
  end

  defp target(_resource), do: {:error, :interaction_effect_identity_required}

  @doc "Loads the current target and original actor before recovery or delivery."
  def delivery_context(event) do
    with {:ok, target} <- load_target(event.resource_type, event.resource_id),
         {:ok, actor} <- load_actor(event.data["actor_id"]),
         {:ok, target} <- request_context(target, event) do
      {:ok, %{target: target, actor: actor}}
    end
  end

  defp request_context(%Article{} = article, %{event: type, data: data})
       when type in ["interaction.upvote_changed", "interaction.collect_changed"] do
    with id when is_integer(id) <- data["community_id"],
         %Community{} = community <- Repo.get(Community, id),
         {:ok, _view} <- CMS.Articles.Store.load_article_for_notification(article.id, community) do
      {:ok, Map.put(article, :community, community)}
    else
      _ -> {:error, ErrorCat.interaction_target_invalid()}
    end
  end

  defp request_context(target, _event), do: {:ok, target}

  defp load_target("article", id) do
    case Repo.get(Article, id) do
      %Article{} = article -> {:ok, article}
      nil -> {:error, ErrorCat.interaction_target_not_found()}
    end
  end

  defp load_target("comment", id) do
    case Repo.get(Comment, id) do
      %Comment{} = comment -> {:ok, comment}
      nil -> {:error, ErrorCat.interaction_target_not_found()}
    end
  end

  defp load_target(_, _), do: {:error, ErrorCat.interaction_target_invalid()}

  defp load_actor(id) when is_integer(id) or is_binary(id) do
    case Repo.get(User, id) do
      %User{} = actor -> {:ok, actor}
      nil -> {:error, ErrorCat.interaction_actor_not_found()}
    end
  end

  defp load_actor(_), do: {:error, ErrorCat.interaction_actor_invalid()}

  @doc "Validates the frozen Post vote independently of later binding and user visibility changes."
  def validate_post_upvote(%CMS.Outbox.Event{
        event: type,
        resource_type: "article",
        resource_id: id,
        data: data,
        operation_ref: operation_ref,
        dedupe_key: key
      })
      when type in @post_upvote_events do
    with {:ok, _} <- Ecto.UUID.cast(id),
         true <- key == DedupeKey.encode([operation_ref, type]),
         {:ok, _} <- post_upvote_payload(type, data) do
      {:ok, :pass}
    else
      _ -> {:error, ErrorCat.interaction_target_invalid()}
    end
  end

  def validate_post_upvote(_event), do: {:error, ErrorCat.interaction_target_invalid()}

  defp post_upvote_payload(
         type,
         %{
           "actor_id" => actor,
           "operation" => operation,
           "community_id" => community,
           "author_user_id" => author,
           "origin_key" => key
         } = data
       )
       when is_integer(actor) and actor > 0 and is_integer(community) and community > 0 and
              is_integer(author) and author > 0 do
    expected = if type == "interaction.post_upvote_added", do: "add", else: "remove"

    if operation == expected and key == DedupeKey.encode([actor, community, author]) do
      CMS.Outbox.Event.project_fields(data, [
        "actor_id",
        "operation",
        "community_id",
        "author_user_id",
        "origin_key"
      ])
    else
      {:error, ErrorCat.interaction_target_invalid()}
    end
  end

  defp post_upvote_payload(_kind, _data), do: {:error, ErrorCat.interaction_target_invalid()}

  @doc "Projects immutable business fields for duplicate Outbox comparison."
  def payload_projection(event, data) do
    case event do
      "interaction.collect_changed" ->
        CMS.Outbox.Event.project_fields(data, ["actor_id", "operation", "community_id"])

      "interaction.emotion_changed" ->
        CMS.Outbox.Event.project_fields(data, ["actor_id", "operation", "emotion", "community_id"])

      type when type in ["interaction.post_upvote_added", "interaction.post_upvote_removed"] ->
        post_upvote_payload(type, data)

      "interaction.upvote_changed" ->
        CMS.Outbox.Event.project_fields(data, ["actor_id", "operation", "community_id"])

      _ ->
        {:error, {:outbox_event_owner_missing, event}}
    end
  end
end
