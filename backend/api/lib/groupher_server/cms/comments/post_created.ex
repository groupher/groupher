defmodule GroupherServer.CMS.Comments.PostCreated do
  @moduledoc """
  Publishes the follow-up work for a top-level Post Comment after its command commits.

      post, comment and summary -> one Outbox intent
        -> frozen review requests and notification jobs + Ticket projection handoff
        -> purge currently bound public cache paths
  """

  import Ecto.Query
  alias GroupherServer.{Analysis, CMS, Jobs, PublicCache, Repo}
  alias CMS.Gate.Context.Scope.Comment, as: CommentContext
  alias CMS.Model.{Article, ArticleBinding, ArtimentReview, Comment, Community}
  alias CMS.Outbox.Event
  alias CMS.Review.RequestSubmission

  @event "comment.post_created"
  @fields ~w(comment_id actor_id community_id comments_revision count_changed ticket_changed mention_notification)

  @doc "Validates the frozen intent and selects its immutable business fields."
  def payload_projection(data) do
    with {:ok,
          %{
            "comment_id" => comment_id,
            "actor_id" => actor_id,
            "community_id" => community_id,
            "comments_revision" => revision,
            "count_changed" => count,
            "ticket_changed" => ticket,
            "mention_notification" => notice
          } = projection} <-
           Event.project_fields(data, @fields),
         true <- Enum.all?([comment_id, actor_id, community_id], &positive_id?/1),
         true <- is_nil(revision) or positive_id?(revision),
         true <- is_boolean(count) and is_boolean(ticket),
         {:ok, frozen} <- frozen_fields(data, community_id),
         contribution? = Map.get(data, "record_contribution", false),
         true <-
           is_boolean(contribution?) and
             (not contribution? or Map.has_key?(frozen, "occurred_at")),
         true <- valid_notice?(notice) do
      {:ok, projection |> Map.merge(frozen) |> Map.put("record_contribution", contribution?)}
    else
      false -> {:error, :invalid_post_comment_event}
      {:error, _reason} = error -> error
    end
  end

  defp positive_id?(id), do: is_integer(id) and id > 0
  defp uuid?(id), do: match?({:ok, _}, Ecto.UUID.cast(id))

  defp frozen_fields(
         %{"binding_id" => id, "occurred_at" => occurred_at, "review" => review} = data,
         community_id
       ) do
    with true <- positive_id?(id) and is_binary(occurred_at),
         {:ok, _, 0} <- DateTime.from_iso8601(occurred_at),
         true <- RequestSubmission.valid_post_comment_snapshot?(review, community_id) do
      {:ok, Map.take(data, ~w(binding_id occurred_at review))}
    else
      _ -> {:error, :invalid_post_comment_event}
    end
  end

  # Committed events with already-created review requests still need delivery.
  defp frozen_fields(%{"review_ids" => ids}, _) when is_list(ids) and ids != [] do
    if Enum.uniq(ids) == ids and Enum.all?(ids, &uuid?/1) do
      {:ok, %{"review_ids" => ids}}
    else
      {:error, :invalid_post_comment_event}
    end
  end

  defp frozen_fields(_, _), do: {:error, :invalid_post_comment_event}

  defp valid_notice?(nil), do: true

  defp valid_notice?(%{
         "source_endpoint_id" => source,
         "published_revision_identity" => revision,
         "notify_user_ids" => users
       }) do
    uuid?(source) and is_binary(revision) and revision != "" and is_list(users) and users != [] and
      Enum.all?(users, &positive_id?/1)
  end

  defp valid_notice?(_notice), do: false

  @doc "Lists first-time Post commenters not yet handed over to the Ticket projection."
  def pending_ticket_changes do
    from(event in Event,
      where:
        event.event == @event and is_nil(event.projections_applied_at) and
          event.data["ticket_changed"] == true
    )
  end

  @doc "Validates immutable identity before delivery or recovery; removed resources can still need cache cleanup."
  def validate_event(%Event{resource_type: "article", resource_id: id, data: data}) do
    with {:ok, _} <- Ecto.UUID.cast(id), {:ok, _} <- payload_projection(data) do
      {:ok, :pass}
    else
      :error -> {:error, :invalid_post_comment_event}
      {:error, _} = error -> error
    end
  end

  def validate_event(_event), do: {:error, :invalid_post_comment_event}

  @doc "Commits the downstream work once, then retries idempotent external cache invalidation."
  def deliver(event) do
    with {:ok, :pass} <- validate_event(event),
         {:ok, _} <- project(event),
         {:ok, _} <- revalidate_contribution(event),
         {:ok, _} <- purge(event) do
      {:ok, :delivered}
    end
  end

  @doc "Atomically registers the durable work covered by the Ticket projection checkpoint."
  def project(event) do
    Repo.transact(fn ->
      pending = from(e in Event, where: e.id == ^event.id and is_nil(e.projections_applied_at))

      case Repo.update_all(pending, set: [projections_applied_at: DateTime.utc_now(:second)]) do
        {0, _} -> {:ok, :already_applied}
        {1, _} -> enqueue_followups(event)
      end
    end)
  end

  defp enqueue_followups(%Event{resource_id: article_id, data: data} = event) do
    with {:ok, _} <- enqueue_reviews(event),
         {:ok, _} <-
           enqueue_notice(data["mention_notification"], data["community_id"], event.operation_ref),
         {:ok, _} <-
           update_ticket(
             data["ticket_changed"],
             article_id,
             data["actor_id"],
             event.operation_ref
           ),
         {:ok, _} <- sync_search(data["count_changed"], article_id),
         {:ok, _} <- subscribe(event),
         {:ok, _} <- record_contribution(data) do
      {:ok, :applied}
    end
  end

  defp record_contribution(%{
         "record_contribution" => true,
         "actor_id" => actor_id,
         "occurred_at" => occurred_at
       }) do
    with {:ok, instant, 0} <- DateTime.from_iso8601(occurred_at) do
      Analysis.record_comment_in_transaction(actor_id, DateTime.to_date(instant))
    end
  end

  defp record_contribution(_data), do: {:ok, :pass}

  defp revalidate_contribution(%Event{
         data: %{"record_contribution" => true, "actor_id" => actor_id}
       }) do
    Analysis.revalidate_comment_user(actor_id)
  end

  defp revalidate_contribution(_event), do: {:ok, :pass}

  defp enqueue_reviews(event) do
    with {:ok, requests} <- review_requests(event) do
      Enum.reduce_while(requests, {:ok, :pass}, fn request, _ ->
        case CMS.Review.Effects.enqueue_artiment_review(request, false) do
          {:ok, _} -> {:cont, {:ok, :pass}}
          {:error, _} = error -> {:halt, error}
        end
      end)
    end
  end

  defp review_requests(%Event{
         resource_id: article_id,
         data: %{"review" => _} = data,
         operation_ref: operation_ref
       }) do
    RequestSubmission.materialize_post_comment(article_id, data, operation_ref)
  end

  defp review_requests(%Event{data: data, operation_ref: operation_ref}) do
    review_ids = data["review_ids"]
    comment_id = data["comment_id"]

    requests =
      Repo.all(
        from(r in ArtimentReview,
          where:
            r.id in ^review_ids and r.operation_ref == ^operation_ref and
              r.comment_id == ^comment_id
        )
      )

    {:ok, requests}
  end

  defp enqueue_notice(nil, _community_id, _operation_ref), do: {:ok, :pass}

  defp enqueue_notice(notice, community_id, operation_ref) do
    CMS.ArtimentMentions.Effects.enqueue_notifications(
      notice["source_endpoint_id"],
      notice["published_revision_identity"],
      operation_ref,
      community_id,
      notice["notify_user_ids"]
    )
  end

  defp update_ticket(false, _id, _actor, _operation_ref), do: {:ok, :pass}

  defp update_ticket(true, id, actor, operation_ref) do
    CMS.Tickets.InteractionIntents.source_changed(
      %Article{id: id, thread: :post},
      actor,
      operation_ref
    )
  end

  defp sync_search(false, _id), do: {:ok, :pass}
  defp sync_search(true, id), do: Jobs.search_index(:sync_article_metrics, :post, id)

  defp subscribe(%Event{data: data, resource_id: article_id}) do
    community_id = data["community_id"]
    comment_id = data["comment_id"]
    actor_id = data["actor_id"]
    scope = CMS.Gate.scope(Comment, nil, :list, CommentContext.all_public())

    query =
      from([comment, gate_comment_binding: binding] in scope,
        where:
          comment.id == ^comment_id and comment.article_id == ^article_id and
            comment.author_id == ^actor_id and
            binding.community_id == ^community_id and
            as(:gate_comment_lifecycle).state == :visible
      )

    if Repo.exists?(query) do
      Jobs.subscribe_community(%Community{id: community_id}, %{id: actor_id})
    else
      {:ok, :subscription_not_required}
    end
  end

  defp purge(%Event{data: %{"comments_revision" => nil}}), do: {:ok, :pass}

  defp purge(%Event{resource_id: post_id}) do
    bindings =
      from(binding in ArticleBinding,
        join: community in Community,
        on: community.id == binding.community_id,
        where: binding.article_id == ^post_id and not is_nil(binding.inner_id),
        select: %{community: community.slug, inner_id: binding.inner_id, thread: "post"}
      )
      |> Repo.all()

    tags =
      Enum.reduce_while(bindings, {:ok, []}, fn binding, {:ok, acc} ->
        case PublicCache.scope_tags(:comments_content_changed, binding) do
          {:ok, [tag]} -> {:cont, {:ok, [tag | acc]}}
          {:error, _} = error -> {:halt, error}
        end
      end)

    with {:ok, tags} <- tags,
         {:ok, _} <- purge_comment_tags(tags) do
      CMS.Tickets.Cache.purge_post(post_id)
    end
  end

  defp purge_comment_tags(tags) do
    tags
    |> Enum.chunk_every(PublicCache.max_tags_per_request())
    |> Enum.reduce_while({:ok, :pass}, fn tags, _ ->
      case PublicCache.cloudflare_purge(tags) do
        {:ok, _} -> {:cont, {:ok, :pass}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end
end
