defmodule GroupherServer.CMS.Tickets.FeedbackProjection do
  @moduledoc """
  Publishes source membership, then reconciles only affected users in each owning
  Ticket and the board. A community worker owns the transaction and its lock.

      Public source facts -> scoped members -> exact board and Ticket summaries
  """
  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, Repo}
  alias CMS.Snapshot.Members
  alias CMS.Tickets.SourceFeedback
  alias CMS.Tickets.Model.{FeedbackMember, FeedbackPath, FeedbackSummary}

  def post(id), do: "post:" <> id
  def ticket(id), do: "ticket:" <> id
  def board, do: "board"

  @doc "Reconciles a changed source from its Gate-visible paths and current facts."
  def refresh(community, post_id, requested) do
    paths =
      from(p in FeedbackPath, where: p.community_id == ^community.id and p.post_id == ^post_id)

    previous = Repo.all(select(paths, [p], p.ticket_id)) |> Enum.sort()

    with {:ok, tickets} <- SourceFeedback.linked_tickets(community, post_id) do
      current = Enum.map(tickets, & &1.ticket_id) |> Enum.sort()
      added = current -- previous
      removed = previous -- current
      changed_paths = added != [] or removed != []
      scope = post(post_id)

      # Check the Article FK once when a source enters the projection. New
      # members lock only its derived identity, never the canonical Post row.
      if added != [] and
           not Repo.exists?(
             from(s in CMS.Tickets.Model.InteractionSource, where: s.id == ^post_id)
           ) do
        {:ok, ^post_id} = CMS.Tickets.InteractionSources.register(:post, post_id)
      end

      Repo.delete_all(where(paths, [p], p.ticket_id in ^removed))

      Repo.insert_all(
        FeedbackPath,
        Enum.map(added, &%{community_id: community.id, post_id: post_id, ticket_id: &1})
      )

      scopes = [board() | Enum.map(Enum.uniq(current ++ previous), &ticket/1)]
      relation_changes = Enum.map(added ++ removed, &ticket/1)

      relation_changes =
        if previous == [] != (current == []),
          do: [board() | relation_changes],
          else: relation_changes

      changes = Map.new(scopes, &{&1, {0, &1 in relation_changes, &1 in relation_changes}})
      changes = Map.put(changes, scope, {0, false, changed_paths})

      batches =
        if changed_paths or requested == :all do
          actors =
            from(m in FeedbackMember,
              where: m.community_id == ^community.id and m.scope == ^scope,
              select: %{user_id: m.user_id}
            )

          actors =
            if current == [],
              do: actors,
              else: union(actors, ^SourceFeedback.candidate_ids(community, post_id))

          from(a in subquery(actors), order_by: a.user_id, select: a.user_id)
          |> Repo.stream(max_rows: 500)
          |> Stream.chunk_every(500)
        else
          Enum.chunk_every(requested, 500)
        end

      result =
        Enum.reduce_while(batches, {:ok, changes}, fn ids, {:ok, totals} ->
          with {:ok, people} <- source_people(community, post_id, ids, current) do
            rows =
              Map.new(people, fn p ->
                {p.user_id,
                 %{
                   user_id: p.user_id,
                   user_ref: p.ref,
                   reasons: Enum.sort(Enum.map(p.reasons, &Atom.to_string/1)),
                   source_count: 1
                 }}
              end)

            {changed, delta} =
              persist_members(community.id, scope, existing(community.id, scope, ids), rows)

            affected = if changed_paths, do: ids, else: changed
            aggregated = update_users(community.id, affected, scopes)

            totals =
              Map.new(totals, fn
                {^scope, {n, dirty, rel}} ->
                  {scope, {n + delta, dirty or changed != [], rel}}

                {target, {n, dirty, rel}} ->
                  {diff, modified} = Map.get(aggregated, target, {0, false})

                  nested_change =
                    changed != [] and
                      (target == board() or target in Enum.map(current, &ticket/1))

                  {target, {n + diff, dirty or modified or nested_change, rel}}
              end)

            {:cont, {:ok, totals}}
          else
            error -> {:halt, error}
          end
        end)

      with {:ok, totals} <- result do
        publish(community.id, totals)
      end
    end
  end

  defp source_people(_community, _id, _actors, []), do: {:ok, []}

  defp source_people(community, id, actors, _tickets) do
    SourceFeedback.source_participants(community, id, actors)
  end

  defp existing(community_id, scope, users) do
    query =
      from(m in FeedbackMember,
        where: m.community_id == ^community_id and m.scope == ^scope,
        select: map(m, [:user_id, :user_ref, :source_count, :reasons])
      )

    query = if users == :all, do: query, else: where(query, [m], m.user_id in ^users)
    Map.new(Repo.all(query), &{&1.user_id, &1})
  end

  defp persist_members(community_id, scope, old, rows) do
    removed = Map.keys(Map.drop(old, Map.keys(rows)))
    writes = Enum.reject(Map.values(rows), &(&1 == Map.get(old, &1.user_id)))

    if removed != [] do
      Repo.delete_all(
        from(m in FeedbackMember,
          where: m.community_id == ^community_id and m.scope == ^scope and m.user_id in ^removed
        )
      )
    end

    writes
    |> Enum.map(
      &Map.merge(&1, %{
        community_id: community_id,
        scope: scope,
        source_post_id: source_id(scope)
      })
    )
    |> Enum.chunk_every(500)
    |> Enum.each(
      &Repo.insert_all(FeedbackMember, &1,
        conflict_target: [:community_id, :scope, :user_id],
        on_conflict: {:replace, [:source_count, :reasons, :user_ref, :source_post_id]}
      )
    )

    {removed ++ Enum.map(writes, & &1.user_id), map_size(rows) - map_size(old)}
  end

  defp source_id("post:" <> id), do: id
  defp source_id("board"), do: nil

  defp update_users(_, [], _), do: %{}

  # Deduplicate each source before projecting its actors into the board. Both
  # sides of the diff are limited to the changed actors and destination scopes.
  defp update_users(community_id, ids, scopes) do
    paths = from(p in FeedbackPath, where: p.community_id == ^community_id)

    users =
      from(m in FeedbackMember,
        where:
          m.community_id == ^community_id and m.user_id in ^ids and not is_nil(m.source_post_id)
      )

    # The UUID join uses the source index in either direction. Collect the
    # board contribution once per source even when many cards share that Post.
    contributions =
      from(m in users,
        join: p in subquery(paths),
        on: p.post_id == m.source_post_id,
        select: {p.ticket_id, m.source_post_id, m.user_id, m.user_ref, m.reasons}
      )
      |> Repo.all()

    by_ticket = Enum.group_by(contributions, fn {id, _, _, _, _} -> ticket(id) end, &elem(&1, 2))
    changes = update_ticket_users(community_id, ids, scopes -- [board()], by_ticket)

    if board() in scopes do
      board_rows =
        contributions
        |> Enum.group_by(&elem(&1, 2))
        |> Map.new(fn {id, sources} ->
          {_, _, _, ref, _} = hd(sources)

          {id,
           %{
             user_id: id,
             user_ref: ref,
             source_count: sources |> MapSet.new(&elem(&1, 1)) |> MapSet.size(),
             reasons: sources |> Enum.flat_map(&elem(&1, 4)) |> Enum.uniq() |> Enum.sort()
           }}
        end)

      {changed, delta} =
        persist_members(community_id, board(), existing(community_id, board(), ids), board_rows)

      Map.put(changes, board(), {delta, changed != []})
    else
      changes
    end
  end

  defp update_ticket_users(_community_id, _ids, [], _by_ticket), do: %{}

  defp update_ticket_users(community_id, ids, scopes, by_ticket) do
    previous =
      from(s in FeedbackSummary,
        where: s.community_id == ^community_id and s.scope in ^scopes,
        select:
          {s.scope,
           fragment("rb64_to_array(? & rb64_build(?::bigint[]))", s.interaction_user_ids, ^ids)}
      )
      |> Repo.all()
      |> Map.new()

    changes =
      Map.new(scopes, fn scope ->
        current = MapSet.new(Map.get(by_ticket, scope, []))
        stored = MapSet.new(Map.get(previous, scope, []))
        joined = MapSet.difference(current, stored) |> Enum.sort()
        left = MapSet.difference(stored, current) |> Enum.sort()
        {scope, {joined, left}}
      end)

    missing =
      for scope <- scopes,
          not Map.has_key?(previous, scope),
          do: %{community_id: community_id, scope: scope}

    Repo.insert_all(FeedbackSummary, missing, on_conflict: :nothing)

    # Cards sharing a source often receive the same set of changes. Apply that
    # delta in one UPDATE, while keeping each card's own previous bitmap.
    changes
    |> Enum.reject(fn {_, delta} -> delta == {[], []} end)
    |> Enum.group_by(&elem(&1, 1), &elem(&1, 0))
    |> Enum.each(fn {{joined, left}, affected} ->
      update_bitmaps(community_id, affected, joined, left)
    end)

    Map.new(changes, fn {scope, {joined, left}} ->
      {scope, {length(joined) - length(left), joined != [] or left != []}}
    end)
  end

  defp update_bitmaps(community_id, scopes, joined, left) do
    from(s in FeedbackSummary,
      where: s.community_id == ^community_id and s.scope in ^scopes,
      update: [
        set: [
          interaction_user_ids:
            fragment(
              "(? | rb64_build(?)) - rb64_build(?)",
              s.interaction_user_ids,
              type(^joined, {:array, :integer}),
              type(^left, {:array, :integer})
            )
        ]
      ]
    )
    |> Repo.update_all([])
  end

  @doc "Reconciles aggregate rows and re-anchors a published count during a rebuild."
  def repair_scope(community_id, scope, users) do
    unless String.starts_with?(scope, "post:") do
      users
      |> Enum.uniq()
      |> Enum.chunk_every(500)
      |> Enum.each(&update_users(community_id, &1, [scope]))
    end

    actual =
      Repo.aggregate(
        from(m in FeedbackMember, where: m.community_id == ^community_id and m.scope == ^scope),
        :count
      )

    prior =
      Repo.one(
        from(s in FeedbackSummary,
          where: s.community_id == ^community_id and s.scope == ^scope,
          select: s.participants_count
        )
      ) || 0

    publish(community_id, %{scope => {actual - prior, true, false}})
  end

  @doc "Replaces a card bitmap and headcount from the independently audited source union."
  def repair_ticket(community_id, scope, ids) do
    prior = Repo.get_by(FeedbackSummary, community_id: community_id, scope: scope)
    count = if prior, do: prior.participants_count, else: 0

    with {:ok, _} <- publish(community_id, %{scope => {length(ids) - count, true, false}}) do
      from(s in FeedbackSummary,
        where: s.community_id == ^community_id and s.scope == ^scope,
        update: [set: [interaction_user_ids: fragment("rb64_build(?::bigint[])", ^ids)]]
      )
      |> Repo.update_all([])

      {:ok, :pass}
    end
  end

  # A user's position below sixth on every source rules them out of the card's
  # top six. The same ordering on source and card bounds rows to six per link.
  defp ticket_previews(community_id, scopes) do
    ids = for "ticket:" <> id <- scopes, do: id

    preview =
      from(m in FeedbackMember,
        join: u in Accounts.Model.User,
        on: u.id == m.user_id,
        where:
          m.community_id == ^community_id and
            m.scope == fragment("'post:' || ?::text", parent_as(:path).post_id),
        order_by: m.user_ref,
        limit: 6,
        select: %{
          ref: m.user_ref,
          id: u.id,
          login: u.login,
          nickname: u.nickname,
          avatar: u.avatar
        }
      )

    from(p in FeedbackPath,
      as: :path,
      where: p.community_id == ^community_id and p.ticket_id in ^ids,
      inner_lateral_join: u in subquery(preview),
      on: true,
      order_by: [p.ticket_id, u.ref],
      select: {p.ticket_id, u}
    )
    |> Repo.all()
    |> Enum.group_by(fn {id, _} -> ticket(id) end, &elem(&1, 1))
    |> Map.new(fn {scope, users} -> {scope, Enum.uniq_by(users, & &1.id) |> Enum.take(6)} end)
  end

  defp publish(community_id, changes) do
    scopes = Map.keys(changes)

    existing =
      Repo.all(
        from(s in FeedbackSummary,
          where: s.community_id == ^community_id and s.scope in ^scopes,
          select: s.scope
        )
      )
      |> MapSet.new()

    changes =
      Enum.filter(changes, fn {key, {_, members, paths}} ->
        members or paths or not MapSet.member?(existing, key)
      end)

    changed_scopes = Enum.map(changes, &elem(&1, 0))

    preview =
      from(m in FeedbackMember,
        join: u in Accounts.Model.User,
        on: u.id == m.user_id,
        where: m.community_id == ^community_id and m.scope == parent_as(:scope).key,
        order_by: m.user_ref,
        limit: 6,
        select: %{
          id: u.id,
          login: u.login,
          nickname: u.nickname,
          avatar: u.avatar,
          ref: m.user_ref
        }
      )

    member_scopes = Enum.reject(changed_scopes, &String.starts_with?(&1, "ticket:"))

    users =
      Repo.all(
        from(s in fragment("SELECT unnest(?::text[]) AS key", ^member_scopes),
          as: :scope,
          inner_lateral_join: u in subquery(preview),
          on: true,
          order_by: [s.key, u.ref],
          select: {s.key, u}
        )
      )
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    users = Map.merge(users, ticket_previews(community_id, changed_scopes))

    rows =
      Enum.map(changes, fn {scope, {delta, members, paths}} ->
        {:ok, sample} = Members.bounded(Map.get(users, scope, []), 6)

        %{
          community_id: community_id,
          scope: scope,
          participants_count: delta,
          membership_revision: if(members, do: 1, else: 0),
          relation_revision: if(paths, do: 1, else: 0),
          preview_users: sample
        }
      end)

    update =
      from(s in FeedbackSummary,
        update: [
          set: [
            participants_count: fragment("? + EXCLUDED.participants_count", s.participants_count),
            membership_revision:
              fragment("? + EXCLUDED.membership_revision", s.membership_revision),
            relation_revision: fragment("? + EXCLUDED.relation_revision", s.relation_revision),
            preview_users: fragment("EXCLUDED.preview_users")
          ]
        ]
      )

    Repo.insert_all(FeedbackSummary, rows,
      conflict_target: [:community_id, :scope],
      on_conflict: update
    )

    {:ok, :pass}
  end
end
