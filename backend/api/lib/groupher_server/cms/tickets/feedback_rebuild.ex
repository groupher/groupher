defmodule GroupherServer.CMS.Tickets.FeedbackRebuild do
  @moduledoc """
  Audits source facts, visible paths and published summaries. Apply mode publishes
  each batch under the normal worker lock. The last committed Post UUID resumes
  a run and dry-run performs no writes.

      Maintenance task -> source audit -> projection repair and checkpoint
  """
  import Ecto.Query
  alias GroupherServer.{CMS, Repo}

  alias CMS.Tickets.{
    InteractionIntents,
    FeedbackProjection,
    Model.InteractionIntent,
    Model.FeedbackMember,
    Model.FeedbackPath,
    Model.FeedbackSummary,
    SourceFeedback
  }

  alias CMS.Model.{ArticleBinding, TicketState}
  alias CMS.Tickets.Model.Source

  def run(community, opts, emit) do
    dry = Keyword.get(opts, :dry_run, false)
    size = Keyword.get(opts, :batch_size, 100)
    cursor = opts[:after]

    if size in 1..500 and (is_nil(cursor) or match?({:ok, _}, Ecto.UUID.cast(cursor))) do
      scan(community, size, cursor, dry, emit, %{
        sources: 0,
        source_differences: 0,
        ticket_differences: 0,
        board_differences: 0
      })
    else
      {:error, :invalid_rebuild_position}
    end
  end

  defp scan(community, size, cursor, dry, emit, report) do
    current =
      from(l in Source,
        left_join: k in CMS.Tickets.Model.InteractionSource,
        on: k.comment_id == l.comment_id,
        join: t in TicketState,
        on: t.article_id == l.ticket_id,
        join: b in ArticleBinding,
        on: b.id == t.article_binding_id,
        where: b.community_id == ^community.id,
        select: %{post_id: coalesce(l.post_id, k.id)}
      )

    previous =
      from(p in FeedbackPath,
        where: p.community_id == ^community.id,
        select: %{post_id: p.post_id}
      )

    queued =
      from(c in InteractionIntent,
        where: c.community_id == ^community.id,
        select: %{post_id: c.post_id}
      )

    candidates = current |> union(^previous) |> union(^queued)

    query =
      from(p in subquery(candidates),
        order_by: p.post_id,
        select: p.post_id,
        limit: ^size
      )

    query = if cursor, do: where(query, [p], p.post_id > ^cursor), else: query

    case Repo.all(query) do
      [] ->
        finalize(community, dry, report)

      ids ->
        result =
          Repo.transact_result(fn ->
            if not dry, do: InteractionIntents.lock(community.id)

            Enum.reduce_while(ids, {:ok, report}, fn id, {:ok, prior} ->
              with {:ok, different} <- source_difference(community, id),
                   {:ok, _} <-
                     reconcile(community, id, different, dry) do
                {:cont,
                 {:ok,
                  %{
                    prior
                    | sources: prior.sources + 1,
                      source_differences: prior.source_differences + different
                  }}}
              else
                error -> {:halt, error}
              end
            end)
          end)

        with {:ok, report} <- result do
          last = List.last(ids)
          emit.(Map.put(report, :after, last))
          scan(community, size, last, dry, emit, report)
        end
    end
  end

  defp reconcile(_, _, _, true), do: {:ok, :pass}

  defp reconcile(community, post_id, different, false) do
    queue =
      from(c in InteractionIntent,
        where: c.community_id == ^community.id and c.post_id == ^post_id
      )

    inputs = Repo.all(queue)
    ids = Enum.map(inputs, & &1.id)
    started = System.monotonic_time(:millisecond)

    with {:ok, _} <- FeedbackProjection.refresh(community, post_id, :all) do
      if different == 1 do
        FeedbackProjection.repair_scope(community.id, FeedbackProjection.post(post_id), [])
      end

      with {:ok, _} <- record_rebuild(community.id, inputs, different, started) do
        InteractionIntents.acknowledge(community.id, post_id, ids)
      end
    end
  end

  defp record_rebuild(_community_id, [], 0, _started), do: {:ok, :pass}

  defp record_rebuild(community_id, inputs, _different, started) do
    CMS.Logs.record_batch(
      community_id,
      inputs,
      %{},
      "rebuilt",
      System.monotonic_time(:millisecond) - started
    )
  end

  defp source_difference(community, post_id) do
    with {:ok, tickets} <- SourceFeedback.linked_tickets(community, post_id),
         {:ok, expected} <- source_members(community, post_id, tickets) do
      paths =
        Repo.all(
          from(p in FeedbackPath,
            where: p.community_id == ^community.id and p.post_id == ^post_id,
            select: p.ticket_id
          )
        )

      {different, _} = compare(community.id, FeedbackProjection.post(post_id), expected)

      {:ok,
       if(different or MapSet.new(paths) != MapSet.new(tickets, & &1.ticket_id), do: 1, else: 0)}
    end
  end

  defp source_members(_, _, []), do: {:ok, %{}}

  defp source_members(community, id, _tickets) do
    with {:ok, people} <- SourceFeedback.source_participants(community, id, :all) do
      {:ok,
       Map.new(people, fn p ->
         {p.user_id,
          %{
            ref: p.ref,
            reasons: Enum.sort(Enum.map(p.reasons, &Atom.to_string/1)),
            sources: 1,
            login: p.login,
            nickname: p.nickname,
            avatar: p.avatar
          }}
       end)}
    end
  end

  defp compare(community_id, scope, expected) do
    saved =
      if String.starts_with?(scope, "ticket:") do
        %{}
      else
        Repo.all(
          from(m in FeedbackMember,
            where: m.community_id == ^community_id and m.scope == ^scope,
            select: {m.user_id, {m.user_ref, m.reasons, m.source_count}}
          )
        )
        |> Map.new()
      end

    desired = Map.new(expected, fn {id, data} -> {id, {data.ref, data.reasons, data.sources}} end)
    summary = Repo.get_by(FeedbackSummary, community_id: community_id, scope: scope)

    preview =
      expected
      |> Enum.sort_by(fn {_, p} -> p.ref end)
      |> Enum.take(6)
      |> Enum.map(fn {id, p} -> {id, p.login, p.nickname, p.avatar} end)

    stored_preview =
      if summary,
        do: Enum.map(summary.preview_users, &{&1.id, &1.login, &1.nickname, &1.avatar}),
        else: []

    count = if summary, do: summary.participants_count, else: 0

    bitmap_matches =
      case scope do
        "ticket:" <> _ when not is_nil(summary) ->
          ids = Map.keys(expected)

          Repo.one!(
            from(s in FeedbackSummary,
              where: s.community_id == ^community_id and s.scope == ^scope,
              select: fragment("? = rb64_build(?::bigint[])", s.interaction_user_ids, ^ids)
            )
          )

        _ ->
          true
      end

    {(not String.starts_with?(scope, "ticket:") and saved != desired) or
       count != map_size(expected) or preview != stored_preview or
       not bitmap_matches, Map.keys(saved)}
  end

  defp finalize(community, dry, report) do
    Repo.transact(
      fn ->
        unless dry, do: InteractionIntents.lock(community.id)

        with {:ok, paths} <- CMS.Tickets.FeedbackReads.paths(community) do
          links = Repo.all(from(p in subquery(paths), select: {p.post_id, p.ticket_id}))

          by_ticket =
            Enum.group_by(links, fn {_, id} -> FeedbackProjection.ticket(id) end, &elem(&1, 0))

          posts = Enum.map(links, &elem(&1, 0)) |> Enum.uniq()
          # Read each source's canonical participants once even when twenty
          # Tickets reference it. Keep only one aggregate owner in memory at a time.
          sources =
            Map.new(posts, fn id ->
              {:ok, members} = source_members(community, id, :visible)
              {id, members}
            end)

          groups = Map.put(by_ticket, FeedbackProjection.board(), posts)

          prior =
            Repo.all(
              from(s in FeedbackSummary,
                where: s.community_id == ^community.id and not like(s.scope, "post:%"),
                select: s.scope
              )
            )

          result =
            Enum.reduce(Enum.uniq(prior ++ Map.keys(groups)), report, fn scope, acc ->
              rows =
                Enum.reduce(Map.get(groups, scope, []), %{}, fn id, members ->
                  Map.merge(members, Map.fetch!(sources, id), fn _, a, b ->
                    %{
                      a
                      | sources: a.sources + b.sources,
                        reasons: Enum.sort(Enum.uniq(a.reasons ++ b.reasons))
                    }
                  end)
                end)

              {different, ids} = compare(community.id, scope, rows)

              if different do
                unless dry do
                  if scope == FeedbackProjection.board() do
                    FeedbackProjection.repair_scope(community.id, scope, ids ++ Map.keys(rows))
                  else
                    FeedbackProjection.repair_ticket(community.id, scope, Map.keys(rows))
                  end
                end

                metric =
                  if scope == FeedbackProjection.board(),
                    do: :board_differences,
                    else: :ticket_differences

                Map.update!(acc, metric, &(&1 + 1))
              else
                acc
              end
            end)

          {:ok, result}
        end
      end,
      timeout: 120_000
    )
  end
end
