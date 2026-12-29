defmodule GroupherServer.CMS.Tickets.FeedbackDirectory do
  @moduledoc """
  Reads public source, member and reverse Ticket pages. Every nested lookup is
  restricted to its current board or Ticket before the public identity is resolved.

      Board or Ticket Drawer
        -> Gate-visible source paths + scoped feedback members
        -> signed page and a public participation summary
  """
  import Ecto.Query
  alias GroupherServer.{Accounts, Analysis, CMS, Repo}
  alias CMS.Tickets.{ErrorCat, FeedbackProjection, FeedbackReads}
  alias CMS.Tickets.Model.{InteractionIntent, FeedbackMember, FeedbackRow, FeedbackSummary}
  alias Helper.ORM.Pagi
  alias Helper.ORM.Pagi.{Order, Page}

  def page(type, community, args, actor) do
    with {:ok, paths} <- FeedbackReads.paths(community),
         {:ok, scope, paths} <- ticket_scope(community, args[:ticket_number], paths),
         {:ok, scope, paths} <- source_scope(args[:source], scope, paths),
         {:ok, _} <- authorize_directory(type, community, scope, paths, actor) do
      lookup(type, community, scope, paths, Map.put(args, :viewer, actor))
    end
  end

  defp authorize_directory(type, _, _, _, _) when type in [:sources, :source_tickets] do
    {:ok, :pass}
  end

  defp authorize_directory(type, community, "post:" <> _, paths, %Accounts.Model.User{} = actor)
       when type in [:participants, :participant_sources] do
    with {id, thread} when thread in [:post, :blog, :changelog, :doc] <-
           Repo.one(from(p in subquery(paths), select: {p.parent_id, p.parent_thread}, limit: 1)) do
      CMS.Insights.authorize(%{id: id, thread: thread}, actor, thread,
        community: community,
        insights_range: :participants
      )
    else
      _ -> {:error, CMS.Gate.ErrorCat.permission_denied()}
    end
  end

  defp authorize_directory(_, _, _, _, _), do: {:error, CMS.Gate.ErrorCat.permission_denied()}

  defp ticket_scope(_, nil, paths), do: {:ok, FeedbackProjection.board(), paths}

  defp ticket_scope(community, number, paths) do
    with {:ok, tickets} <- FeedbackReads.tickets(community),
         id when is_binary(id) <-
           Repo.one(
             from(t in subquery(tickets), where: t.ticket_number == ^number, select: t.ticket_id)
           ) do
      {:ok, FeedbackProjection.ticket(id), from(p in subquery(paths), where: p.ticket_id == ^id)}
    else
      _ -> {:error, ErrorCat.not_found()}
    end
  end

  defp source_scope(nil, scope, paths), do: {:ok, scope, paths}

  defp source_scope(%{source_type: type, source_ref: ref}, _, paths) when is_binary(ref) do
    with {:ok, filtered} <- matching_source(type, ref, paths),
         id when is_binary(id) <-
           Repo.one(from(p in subquery(filtered), select: p.post_id, limit: 1)) do
      {:ok, FeedbackProjection.post(id), filtered}
    else
      _ -> {:error, ErrorCat.not_found()}
    end
  end

  defp source_scope(_, _, _), do: {:error, ErrorCat.not_found()}

  defp matching_source(:comment, ref, paths) do
    with ["COMMENT", code, parent, number] <- String.split(ref, ":", parts: 4),
         {:ok, id} <- Ecto.UUID.cast(parent),
         {n, ""} when n > 0 and n <= 9_223_372_036_854_775_807 <- Integer.parse(number),
         thread when not is_nil(thread) <-
           Enum.find(
             [:post, :blog, :changelog, :doc],
             &(String.upcase(Atom.to_string(&1)) == code)
           ) do
      {:ok,
       from(p in subquery(paths),
         where:
           p.source_type == :comment and p.parent_id == ^id and p.parent_thread == ^thread and
             p.comment_number == ^n
       )}
    else
      _ -> {:error, ErrorCat.not_found()}
    end
  end

  defp matching_source(type, ref, paths) when type in [:post, :blog, :doc, :changelog, :ticket] do
    case Integer.parse(ref) do
      {n, ""} when n > 0 and n <= 2_147_483_647 ->
        {:ok, from(p in subquery(paths), where: p.source_type == ^type and p.inner_id == ^n)}

      _ ->
        {:error, ErrorCat.not_found()}
    end
  end

  defp matching_source(_, _, _), do: {:error, ErrorCat.not_found()}

  defp lookup(type, community, scope, paths, args)
       when type in [:participants, :participant_sources] do
    available = Repo.exists?(paths)

    summary =
      Map.fetch!(
        FeedbackReads.participation(community, %{scope => if(available, do: 1, else: 0)}),
        scope
      )

    cond do
      summary.state != :ready ->
        {:ok, %{state: summary.state, entries: nil, page_info: nil, total_count: nil}}

      not available ->
        paginate(
          type,
          community,
          args,
          summary.membership_revision,
          empty_rows(type),
          order_key(type)
        )

      type == :participants ->
        "post:" <> key = scope
        {:ok, target} = CMS.Tickets.InteractionSources.target(key)
        users = Analysis.current_interaction_users(community.id, target)

        # The account facts are already grouped. Resolve each account through
        # the source membership primary key, including its signed public ref.
        profile =
          from(m in FeedbackMember,
            join: u in Accounts.Model.User,
            on: u.id == m.user_id and u.login != "",
            where:
              m.community_id == ^community.id and m.scope == ^scope and
                m.user_id == parent_as(:current_user).user_id,
            limit: 1,
            select: %{
              user_ref: m.user_ref,
              login: u.login,
              nickname: u.nickname,
              avatar: u.avatar
            }
          )

        members =
          from(f in subquery(users),
            as: :current_user,
            inner_lateral_join: u in subquery(profile),
            on: true,
            select: %{
              user_ref: u.user_ref,
              login: u.login,
              nickname: u.nickname,
              avatar: u.avatar,
              reasons: f.reasons
            }
          )

        members =
          if args[:reason] do
            where(members, [f], ^Atom.to_string(args.reason) in f.reasons)
          else
            members
          end

        paginate(type, community, args, summary.membership_revision, members, :user_ref)

      true ->
        "post:" <> key = scope
        {:ok, target} = CMS.Tickets.InteractionSources.target(key)
        users = Analysis.current_interaction_users(community.id, target)

        sources =
          from(p in subquery(source_rows(paths)),
            join: m in FeedbackMember,
            on:
              m.community_id == ^community.id and
                m.scope == fragment("'post:' || ?::text", p.post_id) and
                m.user_ref == ^args.user_ref,
            join: f in subquery(users),
            on: f.user_id == m.user_id,
            join: u in Accounts.Model.User,
            on: u.id == m.user_id and u.login != "",
            select_merge: %{reasons: f.reasons}
          )

        paginate(type, community, args, summary.membership_revision, sources, :inner_id)
    end
  end

  defp lookup(type, community, scope, paths, args) do
    case continuation_state(args[:pagi], community.id, scope) do
      :ready -> directory_page(type, community, scope, paths, args)
      state -> {:ok, %{state: state, entries: nil, page_info: nil, total_count: nil}}
    end
  end

  # Recheck the current public paths on page one. A continuation must also
  # wait for the relation version affected by a committed hide/unlink.
  defp continuation_state(%{cursor: cursor}, community_id, scope) do
    continuation_state(cursor, community_id, scope)
  end

  defp continuation_state(%{after: cursor}, community_id, scope) when is_binary(cursor) do
    structural =
      from(c in InteractionIntent, where: c.community_id == ^community_id and is_nil(c.user_id))

    query =
      case scope do
        "board" -> structural
        "post:" <> id -> where(structural, [c], c.post_id == ^id)
        "ticket:" <> id -> where(structural, [c], type(^id, Ecto.UUID) in c.ticket_ids)
      end

    case Repo.one(select(query, [c], fragment("bool_or(?)", c.failed))) do
      nil -> :ready
      false -> :pending
      true -> :unavailable
    end
  end

  defp continuation_state(_position, _community_id, _scope), do: :ready

  defp directory_page(type, community, scope, paths, args) do
    version =
      Repo.one(
        from(s in FeedbackSummary,
          where: s.community_id == ^community.id and s.scope == ^scope,
          select: s.relation_revision
        )
      ) || 0

    query =
      case type do
        :sources ->
          source_rows(paths)

        :source_tickets ->
          from(p in subquery(paths),
            distinct: true,
            select: %{inner_id: p.ticket_number, title: p.ticket_title}
          )
      end

    with {:ok, page} <- paginate(type, community, args, version, query, :inner_id) do
      if type == :sources do
        participation = FeedbackReads.participation(community, %{scope => page.total_count})
        {:ok, Map.put(page, :scope_participation, Map.fetch!(participation, scope))}
      else
        {:ok, page}
      end
    end
  end

  defp source_rows(paths) do
    from(p in subquery(paths),
      distinct: true,
      select: %{
        post_id: p.post_id,
        parent_id: p.parent_id,
        parent_thread: p.parent_thread,
        parent_slug: p.parent_slug,
        source_type: p.source_type,
        parent_number: p.parent_number,
        comment_number: p.comment_number,
        inner_id: p.inner_id,
        title: p.title,
        upvotes_count: p.upvotes_count,
        comments_count: p.comments_count,
        views: p.views
      }
    )
  end

  defp order_key(:participants), do: :user_ref
  defp order_key(:participant_sources), do: :inner_id

  defp empty_rows(:participants) do
    from(m in FeedbackMember, where: false, select: %{user_ref: m.user_ref})
  end

  defp empty_rows(:participant_sources) do
    from(b in CMS.Model.ArticleBinding,
      where: false,
      select: %{inner_id: b.inner_id, post_id: b.article_id}
    )
  end

  defp paginate(type, community, args, revision, rows, key) do
    query = from(r in subquery(rows))

    identity =
      {community.id, args[:ticket_number], args[:reason], args[:source], args[:user_ref],
       revision}

    fingerprint = :crypto.hash(:sha256, :erlang.term_to_binary(identity)) |> Base.url_encode64()

    keys = if type in [:sources, :participant_sources], do: [:inner_id, :post_id], else: [key]

    with {:ok, order} <-
           Order.new(%{
             fields: keys,
             cursor_fields: keys,
             directions: Enum.map(keys, fn _ -> :asc end)
           }),
         {:ok, page} <-
           Pagi.run(query, args[:pagi],
             for: FeedbackRow,
             order: order,
             surface: "ticket_feedback_" <> Atom.to_string(type),
             query_fingerprint: fingerprint
           ) do
      total =
        case page do
          %Page.Offset{total_count: total} -> total
          %Page.Cursor{} -> Repo.aggregate(query, :count)
        end

      {:ok,
       %{
         state: :ready,
         revision: revision,
         total_count: total,
         entries: decorate(type, community, page.entries, args.viewer),
         page_info: Page.info(page)
       }}
    end
  end

  defp roster_articles(rows, %Accounts.Model.User{id: id}) do
    ids = for row <- rows, row.parent_thread != :ticket, do: row.parent_id

    if GroupherServer.Passport.system_root?(id) == {:ok, true} do
      MapSet.new(ids)
    else
      {:ok, grants} =
        CMS.Gate.PassportAccess.Scope.Query.local_articles(
          CMS.Model.Article,
          id,
          GroupherServer.Passport.GateAction.article_insights_participants_read()
        )

      from(a in grants, where: a.id in ^ids, select: a.id) |> Repo.all() |> MapSet.new()
    end
  end

  defp roster_articles(_, _), do: MapSet.new()

  defp decorate(type, community, rows, actor) when type in [:sources, :participant_sources] do
    keys = Map.new(rows, &{FeedbackProjection.post(&1.post_id), 1})
    summaries = FeedbackReads.participation(community, keys)

    allowed = roster_articles(rows, actor)

    Enum.map(rows, fn row ->
      ref =
        if row.source_type == :comment do
          CMS.SearchArtiments.Artiment.comment_ref(
            row.parent_thread,
            row.parent_id,
            row.comment_number
          )
        else
          to_string(row.inner_id)
        end

      Map.merge(row, %{
        can_read_participants: MapSet.member?(allowed, row.parent_id),
        source_ref: ref,
        reasons: Enum.map(Map.get(row, :reasons, []), &String.to_existing_atom/1),
        participation:
          Map.update!(summaries[FeedbackProjection.post(row.post_id)], :preview_users, fn
            nil -> nil
            _ -> []
          end)
      })
    end)
  end

  defp decorate(:participants, _, rows, _) do
    Enum.map(
      rows,
      &Map.update!(&1, :reasons, fn reasons ->
        Enum.map(reasons, fn r -> String.to_existing_atom(r) end)
      end)
    )
  end

  defp decorate(_, _, rows, _), do: rows
end
