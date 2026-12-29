defmodule GroupherServer.CMS.Tickets.VisibleSources do
  @moduledoc """
  Public source links in a community, independent of whether their Ticket is
  published. Public card readers additionally join the Ticket Gate scope.

      Article or direct comment -> public parent and source -> Ticket link
  """
  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Gate.Context.Scope

  alias CMS.Interactions.Model.ReactionStats

  alias CMS.Model.{
    ArticleBinding,
    Article,
    ArticlePublic,
    ArticleStats,
    Comment,
    TicketState
  }

  alias CMS.Tickets.Model.{InteractionSource, Source}

  @doc "成员详情只关联同社区可见的原 Post，匿名读取使用公开来源。"
  def detail_links(community, nil), do: links(community)

  def detail_links(community, %GroupherServer.Accounts.Model.User{} = viewer) do
    case CMS.Communities.PrivateMembers.boundary(community.id) do
      {:ok, 0} -> links(community)
      {:ok, _} -> direct_links(:post, community, viewer)
    end
  end

  @doc "私有社区发布仅核对本社区已公开给成员的原 Post，预览和提交使用同一范围。"
  def publication_links(community) do
    case CMS.Communities.PrivateMembers.boundary(community.id) do
      {:ok, 0} ->
        links(community)

      {:ok, _} ->
        owner = Repo.get!(GroupherServer.Accounts.Model.User, community.user_id)
        direct_links(:post, community, owner)
    end
  end

  @doc "Returns the currently readable source links in this community."
  def links(community) do
    kinds =
      from(s in Source,
        join: t in TicketState,
        on: t.article_id == s.ticket_id,
        join: b in ArticleBinding,
        on: b.id == t.article_binding_id,
        left_join: c in Comment,
        on: c.id == s.comment_id,
        where: b.community_id == ^community.id,
        distinct: true,
        select: {s.type, c.thread}
      )
      |> Repo.all()

    links =
      case kinds do
        [] ->
          where(direct_links(:post, community), false)

        [first | rest] ->
          Enum.reduce(rest, for_kind(first, community), fn type, rows ->
            union_all(rows, ^for_kind(type, community))
          end)
      end

    owners =
      from(t in TicketState,
        join: b in ArticleBinding,
        on: b.id == t.article_binding_id,
        where: b.community_id == ^community.id,
        select: t.article_id
      )

    from(s in subquery(links), where: s.ticket_id in subquery(owners))
  end

  defp for_kind({:comment, thread}, community), do: comment_links(thread, community)
  defp for_kind({thread, nil}, community), do: direct_links(thread, community)

  defp direct_links(thread, community, viewer \\ nil) do
    parent = article(thread, community, viewer)

    from(s in Source,
      join: a in subquery(parent),
      on: a.article_id == s.post_id,
      where: s.type == ^thread,
      select: %{
        ticket_id: s.ticket_id,
        source_id: s.id,
        source_type: s.type,
        post_id: s.post_id,
        parent_id: a.article_id,
        thread: a.thread,
        parent_number: a.inner_id,
        inner_id: a.inner_id,
        comment_number: type(^nil, :integer),
        title: a.title,
        parent_slug: a.parent_slug,
        snapshot_id: a.snapshot_id,
        upvotes_count: a.upvotes_count,
        comments_count: a.comments_count,
        views: a.views
      }
    )
  end

  defp comment_links(thread, community) do
    parent = article(thread, community)

    visible =
      CMS.Gate.scope(
        Comment,
        nil,
        :list,
        Scope.Comment.for_thread(thread, community_id: community.id)
      )

    comments =
      from([c, gate_comment_lifecycle: l] in visible,
        where: l.state == :visible,
        select: %{
          id: c.id,
          article_id: c.article_id,
          inner_id: c.inner_id,
          replies_count: c.replies_count
        }
      )

    from(s in Source,
      join: c in subquery(comments),
      on: c.id == s.comment_id,
      join: k in InteractionSource,
      on: k.comment_id == c.id,
      join: a in subquery(parent),
      on: a.article_id == c.article_id,
      left_join: cr in ReactionStats,
      on: cr.comment_id == c.id and cr.type == "upvote" and cr.emotion == "fixed",
      where: s.type == :comment,
      select: %{
        ticket_id: s.ticket_id,
        source_id: s.id,
        source_type: s.type,
        post_id: k.id,
        parent_id: a.article_id,
        thread: a.thread,
        parent_number: a.inner_id,
        inner_id: c.id,
        comment_number: c.inner_id,
        title: a.title,
        parent_slug: a.parent_slug,
        snapshot_id: a.snapshot_id,
        upvotes_count: coalesce(cr.count, 0),
        comments_count: c.replies_count,
        views: 0
      }
    )
  end

  defp article(thread, community, viewer \\ nil)

  defp article(:ticket, community, nil) do
    {:ok, tickets} = CMS.Gate.scope(TicketState, nil, :list, Scope.Ticket.public(community))

    from([ticket_state: t, ticket_binding: b, ticket_article: a, ticket_public: p] in tickets,
      select: %{
        article_id: t.article_id,
        thread: a.thread,
        inner_id: b.inner_id,
        title: p.title,
        parent_slug: p.slug,
        snapshot_id: p.snapshot_id,
        upvotes_count: 0,
        comments_count: 0,
        views: 0
      }
    )
  end

  defp article(thread, community, viewer) do
    context = if thread == :doc, do: Scope.Doc.public(), else: Scope.Article.public(thread)
    scope = CMS.Gate.scope(Article, viewer, :read, context)

    from([a, gate_article_binding: b] in scope,
      join: p in ArticlePublic,
      on: p.article_id == a.id,
      left_join: stats in ArticleStats,
      on: stats.article_id == a.id,
      left_join: r in ReactionStats,
      on: r.article_id == a.id and r.type == "upvote" and r.emotion == "fixed",
      where: b.community_id == ^community.id,
      where:
        not exists(
          from(r in CMS.Model.ArticleReviewBlock,
            where:
              r.article_id == parent_as(:gate_article_lifecycle).article_id and
                is_nil(r.resolved_at),
            where: is_nil(r.community_id) or r.community_id == ^community.id,
            select: 1
          )
        ),
      select: %{
        article_id: a.id,
        thread: a.thread,
        inner_id: b.inner_id,
        title: p.title,
        parent_slug: p.slug,
        snapshot_id: p.snapshot_id,
        upvotes_count: coalesce(r.count, 0),
        comments_count: coalesce(stats.comments_count, 0),
        views: coalesce(stats.views, 0)
      }
    )
  end
end
