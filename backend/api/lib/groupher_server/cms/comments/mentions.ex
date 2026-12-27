defmodule GroupherServer.CMS.Comments.Mentions do
  @moduledoc """
  在评论命令内为审核和关系登记准备同一份选版证据。

      Comment create or edit -> selected body -> current Mention edges
  """

  alias GroupherServer.CMS
  alias CMS.Model.{Article, Comment, CommentBody}

  @doc "使用创建或回复命令已写入的完整正文。"
  def created(%Comment{article_id: id} = comment, %Article{id: id}, operation_ref, community_id) do
    update(comment, operation_ref, community_id)
  end

  @doc "在写入事务内一次投影，后续审核与关系登记持有相同版本。"
  def update(
        %Comment{body: %CommentBody{project_selection: :full} = body} = comment,
        operation_ref,
        community_id
      )
      when is_integer(community_id) and community_id > 0 do
    fields = [:version, :body_hash, :plain_text, :written_references]

    with {:ok, binding} <- CMS.Articles.Bindings.fetch_binding(comment.article_id, community_id),
         {:ok, projection} <- CMS.FrontDesk.project(body, fields),
         {:ok, selection} <-
           CMS.Mentions.prepare_comment_in_transaction(
             comment,
             binding,
             operation_ref,
             projection
           ),
         {:ok, review} <- CMS.Review.Media.comment_evidence(body, community_id, projection) do
      {:ok, %{selection: selection, review: review}}
    end
  end

  def update(_, _, _), do: {:error, :comment_mention_source_missing}
end
