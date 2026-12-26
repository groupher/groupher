defmodule GroupherServer.CMS.Comments.Mentions do
  @moduledoc """
  Captures a published Comment body inside its owning Command transaction.

      Comment create or edit -> selected body -> current Mention edges
  """

  alias GroupherServer.CMS
  alias CMS.Model.{Article, Comment, CommentBody}

  @doc "使用创建或回复命令已写入的完整正文。"
  def created(%Comment{article_id: id} = comment, %Article{id: id}, operation_ref, community_id) do
    mode =
      if comment.thread == :post and is_nil(comment.root_comment_id), do: :deferred, else: :direct

    update(comment, operation_ref, community_id, mode)
  end

  @doc "原社区的绑定必须存在，禁止从其他镜像补选。"
  def update(comment, operation_ref, community_id, mode \\ :direct)

  def update(%Comment{body: %CommentBody{}} = comment, operation_ref, community_id, mode)
      when is_integer(community_id) and community_id > 0 do
    with {:ok, binding} <- CMS.Articles.Bindings.fetch_binding(comment.article_id, community_id) do
      CMS.Mentions.capture_comment_in_transaction(comment, binding, operation_ref, mode)
    end
  end

  def update(_, _, _, _), do: {:error, :comment_mention_source_missing}
end
