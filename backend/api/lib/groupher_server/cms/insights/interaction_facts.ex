defmodule GroupherServer.CMS.Insights.InteractionFacts do
  @moduledoc """
  Current publicly effective interactions on an article or a single comment.

      CMS public source and reaction facts -> user, method and emotion

  This query supplies the backend summaries. A roster caller
  must also authorize disclosure of the identities on the requested source.
  """

  import Ecto.Query
  alias GroupherServer.CMS
  alias CMS.Gate.Context.Scope

  alias CMS.Model.{
    Article,
    ArticleUpvote,
    ArticleUserEmotion,
    Comment,
    CommentReply,
    CommentUpvote,
    CommentUserEmotion
  }

  @doc "Returns the facts for one public source in the specified community."
  def facts(_community_id, {:article, :ticket, _id}) do
    # Tickets expose their own workflow. Their linked sources do not recursively
    # become direct Article reactions when another Ticket references them.
    from(v in ArticleUpvote,
      where: false,
      select: %{user_id: v.user_id, method: "upvote", emotion: type(^nil, :string)}
    )
  end

  def facts(community_id, {:article, thread, id}) do
    context = if thread == :doc, do: Scope.Doc.public(), else: Scope.Article.public(thread)
    public = CMS.Gate.scope(Article, nil, :read, context)

    target =
      from(a in public,
        where: a.id == ^id and as(:gate_community).id == ^community_id,
        select: a.id
      )

    comments = visible_comments(thread, community_id)

    authors =
      from(c in comments,
        where: c.article_id in subquery(target),
        select: %{user_id: c.author_id, method: "comment", emotion: type(^nil, :string)}
      )

    reactions(ArticleUpvote, ArticleUserEmotion, :article_id, target, authors)
  end

  def facts(community_id, {:comment, thread, id}) do
    visible = visible_comments(thread, community_id)
    target = from(c in visible, where: c.id == ^id, select: c.id)

    authors =
      from(c in visible,
        join: r in CommentReply,
        on: r.comment_id == c.id,
        where: r.reply_to_comment_id in subquery(target),
        select: %{user_id: c.author_id, method: "comment", emotion: type(^nil, :string)}
      )

    reactions(CommentUpvote, CommentUserEmotion, :comment_id, target, authors)
  end

  defp visible_comments(thread, community_id) do
    Comment
    |> CMS.Gate.scope(nil, :list, Scope.Comment.for_thread(thread, community_id: community_id))
    |> where([gate_comment_lifecycle: c], c.state == :visible)
  end

  defp reactions(vote_schema, emotion_schema, key, target, authors) do
    votes =
      from(v in vote_schema,
        where: field(v, ^key) in subquery(target),
        select: %{user_id: v.user_id, method: "upvote", emotion: type(^nil, :string)}
      )

    emotions =
      from(e in emotion_schema,
        where: field(e, ^key) in subquery(target),
        select: %{user_id: e.user_id, method: "emotion", emotion: e.emotion}
      )

    votes |> union(^emotions) |> union(^authors)
  end
end
