defmodule GroupherServer.CMS.Comments.Mentions do
  @moduledoc """
  Captures a published Comment body inside its owning Command transaction.

      Comment create or edit -> selected body -> current Mention edges
  """

  alias GroupherServer.{CMS, Repo}
  alias CMS.Artiment.PlateJSON
  alias CMS.ArtimentMentions
  alias CMS.Model.{Article, Comment, CommentBody}

  @doc "Updates the graph for one selected Comment body in the owning transaction."
  def update(%Comment{id: id}, operation_ref, community_id)
      when is_binary(operation_ref) and (is_nil(community_id) or is_integer(community_id)) do
    with %Comment{} = comment <- Repo.get(Comment, id),
         %CommentBody{} = body <- Repo.get_by(CommentBody, comment_id: id) do
      case Repo.get(Article, comment.article_id) do
        %Article{visibility: :admins_only} -> {:ok, :unchanged}
        %Article{} -> capture_comment_body(comment, body, operation_ref, community_id)
        nil -> {:error, :comment_parent_article_missing}
      end
    else
      nil -> {:error, :comment_mention_source_missing}
    end
  end

  def update(_, _, _), do: {:error, :comment_mention_source_missing}

  @doc "Captures the body inserted by the current Comment command before commit."
  def created(_comment, %Article{visibility: :admins_only}, _operation_ref, _community_id) do
    {:ok, :unchanged}
  end

  def created(
        %Comment{id: id, article_id: article_id, body: %CommentBody{comment_id: id} = body} =
          comment,
        %Article{id: article_id},
        operation_ref,
        community_id
      ) do
    capture =
      if comment.thread == :post and is_nil(comment.root_comment_id) do
        &ArtimentMentions.capture_created_post_comment/3
      else
        &ArtimentMentions.update/3
      end

    capture_comment_body(comment, body, operation_ref, community_id, capture)
  end

  defp capture_comment_body(
         comment,
         body,
         operation_ref,
         community_id,
         capture \\ &ArtimentMentions.update/3
       )

  defp capture_comment_body(
         %Comment{id: id, article_id: article_id, thread: thread},
         %CommentBody{version: version, body_hash: hash, json: json, updated_at: updated_at},
         operation_ref,
         requested_community_id,
         capture
       )
       when is_integer(id) and is_binary(article_id) and is_integer(version) and is_binary(hash) and
              is_binary(json) do
    with {:ok, ast} <- PlateJSON.decode(json),
         {:ok, community_id} <- comment_community_id(thread, article_id, requested_community_id),
         true <- match?(%DateTime{}, updated_at),
         {:ok, captured} <-
           capture.(
             %{
               type: :comment,
               comment_id: id,
               parent: %{type: thread, article_id: article_id}
             },
             %{
               published_revision_identity: "#{id}:#{version}:#{hash}",
               ast: ast,
               community_id: community_id,
               mentioned_at: updated_at
             },
             operation_ref
           ) do
      {:ok, captured}
    else
      false -> {:error, :comment_mention_time_missing}
      {:error, _reason} = error -> error
      _ -> {:error, :comment_mention_source_missing}
    end
  end

  defp capture_comment_body(_, _, _, _, _), do: {:error, :comment_mention_source_missing}

  defp comment_community_id(:doc, _article_id, community_id) when is_integer(community_id) do
    {:ok, community_id}
  end

  defp comment_community_id(:doc, _article_id, _community_id) do
    {:error, :scope_context_missing}
  end

  defp comment_community_id(_thread, _article_id, community_id) when is_integer(community_id) do
    {:ok, community_id}
  end

  defp comment_community_id(_thread, _article_id, _) do
    {:error, :scope_context_missing}
  end
end
