defmodule GroupherServer.CMS.Tickets.FeedbackReads do
  @moduledoc """
  Combines Gate-visible Ticket paths with ArticleStats and separately versioned
  participation. The same source query supplies cards, board totals and drawers.

      Public Ticket scope -> visible source metrics -> feedback summaries
  """
  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.TicketState
  alias CMS.Gate.Context.Scope.Ticket, as: TicketContext
  alias CMS.Tickets.FeedbackProjection
  alias CMS.Tickets.Model.{InteractionIntent, FeedbackPath, FeedbackSummary}

  @doc "Shares a PostgreSQL snapshot across authorization, membership and metrics."
  def snapshot(read) do
    if Repo.in_transaction?() or sandbox_transaction?() do
      read.()
    else
      Repo.transact(fn ->
        Repo.query!("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ")
        read.()
      end)
    end
  end

  # SQL Sandbox opens its owner transaction outside Ecto.Repo. Its checkout
  # controls isolation in exactly the same way as a caller-owned transaction.
  defp sandbox_transaction? do
    Repo.config()[:pool] == Ecto.Adapters.SQL.Sandbox and
      DBConnection.status(Ecto.Adapter.lookup_meta(Repo).pid) == :transaction
  end

  def tickets(community) do
    with {:ok, scope} <- CMS.Gate.scope(TicketState, nil, :list, TicketContext.public(community)) do
      {:ok,
       from([ticket_state: t, ticket_binding: b, ticket_public: p] in scope,
         select: %{ticket_id: t.article_id, ticket_number: b.inner_id, title: p.title}
       )}
    end
  end

  def paths(community) do
    with {:ok, tickets} <- tickets(community) do
      links = CMS.Tickets.VisibleSources.links(community)

      {:ok,
       from(t in subquery(tickets),
         join: s in subquery(links),
         on: s.ticket_id == t.ticket_id,
         select_merge: %{
           ticket_number: t.ticket_number,
           ticket_title: t.title,
           post_id: s.post_id,
           source_id: s.source_id,
           source_type: s.source_type,
           parent_id: s.parent_id,
           parent_thread: s.thread,
           parent_number: s.parent_number,
           parent_slug: s.parent_slug,
           comment_number: s.comment_number,
           inner_id: s.inner_id,
           title: s.title,
           upvotes_count: s.upvotes_count,
           comments_count: s.comments_count,
           views: s.views
         }
       )}
    end
  end

  def board_summary(community) do
    with {:ok, tickets} <- tickets(community),
         {:ok, paths} <- paths(community) do
      tickets_count = Repo.one(from(t in subquery(tickets), select: count()))
      source_count = Repo.one(from(p in subquery(paths), select: count(p.post_id, :distinct)))
      key = FeedbackProjection.board()

      {:ok,
       %{
         tickets_count: tickets_count,
         source_count: source_count,
         participation: Map.fetch!(participation(community, %{key => source_count}), key)
       }}
    end
  end

  def ticket_summaries(community, ids) do
    with {:ok, paths} <- paths(community) do
      {:ok, summaries(community, ids, paths)}
    end
  end

  @doc "已通过成员 Gate 的详情只统计本人可见的原来源。"
  def member_summary(community, id, %GroupherServer.Accounts.Model.User{} = viewer) do
    links = CMS.Tickets.VisibleSources.detail_links(community, viewer)
    Map.fetch!(summaries(community, [id], links), id)
  end

  defp summaries(community, ids, paths) do
    metrics =
      Repo.all(
        from(p in subquery(paths),
          where: p.ticket_id in ^ids,
          group_by: p.ticket_id,
          select: %{
            ticket_id: p.ticket_id,
            source_count: count(),
            upvotes_count: type(sum(p.upvotes_count), :integer),
            comments_count: type(sum(p.comments_count), :integer),
            views: type(sum(p.views), :integer)
          }
        )
      )
      |> Map.new(&{&1.ticket_id, &1})

    zero = %{source_count: 0, upvotes_count: 0, comments_count: 0, views: 0}

    scopes =
      Map.new(ids, &{FeedbackProjection.ticket(&1), Map.get(metrics, &1, zero).source_count})

    states = participation(community, scopes)

    Map.new(ids, fn id ->
      {id,
       Map.put(
         Map.get(metrics, id, zero),
         :participation,
         Map.fetch!(states, FeedbackProjection.ticket(id))
       )}
    end)
  end

  def participation(community, scopes) do
    keys = Map.keys(scopes)

    summaries =
      Repo.all(
        from(s in FeedbackSummary, where: s.community_id == ^community.id and s.scope in ^keys)
      )
      |> CMS.ShadowSync.users_in([:preview_users], mode: :blocking)
      |> Map.new(&{&1.scope, &1})

    dirty = dirty_scopes(community.id, keys)

    Map.new(scopes, fn {key, sources} ->
      saved = summaries[key]

      state =
        cond do
          sources == 0 -> :ready
          Map.has_key?(dirty, key) -> dirty[key]
          is_nil(saved) -> :pending
          true -> :ready
        end

      result =
        case {state, sources} do
          {:ready, 0} ->
            %{
              state: :ready,
              participants_count: 0,
              preview_users: [],
              membership_revision: if(saved, do: saved.membership_revision, else: 0)
            }

          {:ready, _} ->
            %{
              state: :ready,
              participants_count: saved.participants_count,
              preview_users: saved.preview_users,
              membership_revision: saved.membership_revision
            }

          _ ->
            %{state: state, participants_count: nil, preview_users: nil, membership_revision: nil}
        end

      {key, result}
    end)
  end

  defp dirty_scopes(_community_id, []), do: %{}

  defp dirty_scopes(community_id, keys) do
    scopes = Enum.map(keys, &scope_row/1)
    types = %{key: :string, board: :boolean, post_id: Ecto.UUID, ticket_id: Ecto.UUID}

    changes =
      from(c in InteractionIntent,
        where: c.community_id == ^community_id,
        where:
          parent_as(:scope).board or c.post_id == parent_as(:scope).post_id or
            fragment("? @> ARRAY[?]::uuid[]", c.ticket_ids, parent_as(:scope).ticket_id),
        select: 1
      )

    # The source may feed boards outside the community where the vote was cast.
    # Until the worker creates the scoped changes, use the published source paths.
    upvotes = CMS.Interactions.pending_ticket_changes()

    comments =
      select(
        CMS.Comments.PostCreated.pending_ticket_changes(),
        [event],
        map(event, [:resource_id, :status])
      )

    pending_events = union_all(upvotes, ^comments)

    intents =
      from(e in subquery(pending_events),
        join: path in FeedbackPath,
        on: e.resource_id == type(path.post_id, :string) and path.community_id == ^community_id,
        where:
          parent_as(:scope).board or path.post_id == parent_as(:scope).post_id or
            path.ticket_id == parent_as(:scope).ticket_id,
        select: 1
      )

    failed_changes = where(changes, [c], c.failed)
    failed_intents = where(intents, [e], e.status == "failed")

    from(scope in values(scopes, types),
      as: :scope,
      where: exists(subquery(changes)) or exists(subquery(intents)),
      select: {scope.key, exists(subquery(failed_changes)) or exists(subquery(failed_intents))}
    )
    |> Repo.all()
    |> Map.new(fn {key, failed} -> {key, if(failed, do: :unavailable, else: :pending)} end)
  end

  defp scope_row(key) do
    base = %{key: key, board: false, post_id: nil, ticket_id: nil}

    case key do
      "board" -> %{base | board: true}
      "post:" <> id -> %{base | post_id: id}
      "ticket:" <> id -> %{base | ticket_id: id}
    end
  end
end
