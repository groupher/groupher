Code.require_file("../../../../../../scripts/experiments/interaction-a0/boundary.exs", __DIR__)
Code.require_file("../../../../../../scripts/experiments/interaction-a0/runtime.exs", __DIR__)
Code.require_file("../../../../../../scripts/experiments/interaction-a0/analysis.exs", __DIR__)

Code.require_file(
  "../../../../../../scripts/experiments/interaction-a0/analysis-source.exs",
  __DIR__
)

Code.require_file(
  "../../../../../../scripts/experiments/interaction-a0/core-architecture/paths.exs",
  __DIR__
)

Code.require_file(
  "../../../../../../scripts/experiments/interaction-a0/p4-1-auto-consumption/source-scanner.exs",
  __DIR__
)

defmodule InteractionA0.P41AutoTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  import Phoenix.ConnTest
  import Plug.Conn
  import GroupherServer.Support.Factory
  import GroupherServer.Test.ConnSimulator
  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.{ArticleBinding, ArticleUpvote}
  alias InteractionA0.AnalysisRepo, as: AR
  alias InteractionA0.BackgroundRepo, as: Bg
  alias InteractionA0.P41.SourceScanner
  alias InteractionA0.AnalysisRecovery
  alias InteractionA0.Analysis, as: A
  alias InteractionA0.AnalysisSource, as: S
  @endpoint InteractionA0.Diagnostics.Endpoint
  @moduletag :performance
  @moduletag skip:
               System.get_env("TEST_REF_ISOLATED") != "1" or
                 System.get_env("A0_P41_AUTO") != "1"
  @moduletag timeout: 120_000

  setup_all do
    target = Application.fetch_env!(:groupher_server, :managed_database_target)
    assert target[:database] == "groupher_groupher_d6af7f10_d6af7f107ce11860_test"
    {:ok, runtime} = InteractionA0.Runtime.prepare()
    on_exit(fn -> InteractionA0.Runtime.restore(runtime) end)

    start_supervised!(
      {AR, Keyword.merge(Repo.config(), pool: DBConnection.ConnectionPool, pool_size: 2)}
    )

    Ecto.Migrator.up(AR, 20_991_218_000_003, InteractionA0.AnalysisMigration, log: false)
    Ecto.Migrator.up(AR, 20_991_218_000_006, InteractionA0.AnalysisArchiveMigration, log: false)

    Ecto.Migrator.up(AR, 20_991_219_000_008, InteractionA0.AnalysisPendingIndexMigration,
      log: false
    )

    start_supervised!(
      {Oban,
       name: :a0_boundary_oban,
       repo: Bg,
       prefix: InteractionA0.Runtime.jobs_prefix(),
       queues: [a0_boundary_dispatch: 1, a0_boundary_stats: 2, a0_boundary_preview: 1],
       plugins: [],
       testing: :disabled}
    )

    start_supervised!({InteractionA0.BackgroundScanner, group: :g4, poll_ms: 50})
    :ok
  end

  test "normal automatic consumption after last request" do
    f = fixture()
    jobs_before = jobs()
    {scanner, recovery, _fault} = workers(f, 0)
    [a, b, c] = f.actors
    first = request(f, a, :add)
    commands = [first, request(f, b, :add), request(f, a, :remove), request(f, c, :add)]
    replay = request(f, a, :add, first.command, "CHANGED", false)
    noop = request(f, b, :add, Ecto.UUID.generate(), "UNCHANGED", true)
    assert replay.ref == first.ref
    stopped = tick()
    observed = await(f, scanner, recovery, 4, "normal", fn snap -> complete?(snap, 4) end)
    result = verify(f, commands, [c.id, b.id], observed)
    after_idle = stable(f, scanner, recovery, observed, "normal")

    record("normal", %{
      commands: commands,
      additional: [replay, noop],
      stopped_ms: stopped,
      observed: observed,
      result: result,
      after_idle: after_idle,
      jobs_before: jobs_before,
      jobs_after: jobs()
    })
  end

  test "Analysis rollback isolates other consumers then automatically recovers without input" do
    f = fixture()
    jobs_before = jobs()
    {scanner, recovery, fault} = workers(f, 1)
    [a, b | _] = f.actors
    commands = [request(f, a, :add), request(f, b, :add), request(f, a, :remove)]
    stopped = tick()

    blocked =
      await(f, scanner, recovery, 3, "fault", fn snap ->
        snap.source_pending == 3 and snap.dispatch_done and snap.projection_done and
          snap.scanner.failures >= 2 and snap.ledger == []
      end)

    assert blocked.current.status == :partial and blocked.current.value == nil
    assert blocked.closed.status == :complete
    assert blocked.analysis_pending == 0 and blocked.scanner.transferred == 0
    before = projection(f.article, [b.id])

    record("fault-held", %{
      commands: commands,
      stopped_ms: stopped,
      observed: blocked,
      projection: before
    })

    # The only recovery action is changing the fault flag. No wakeup message is sent.
    released = tick()
    :atomics.put(fault, 1, 0)
    observed = await(f, scanner, recovery, 3, "recovered", fn snap -> complete?(snap, 3) end)
    assert observed.scanner.failures >= 2
    assert observed.scanner.transferred == 3
    assert Enum.map(blocked.events, & &1.id) == Enum.map(observed.events, & &1.id)
    result = verify(f, commands, [b.id], observed)
    assert result.projection == before
    after_idle = stable(f, scanner, recovery, observed, "recovered")
    assert projection(f.article, [b.id]) == before

    record("recovered", %{
      commands: commands,
      stopped_ms: stopped,
      released_ms: released,
      observed: observed,
      result: result,
      after_idle: after_idle,
      jobs_before: jobs_before,
      jobs_after: jobs(),
      fault_projection: before
    })
  end

  defp workers(f, enabled) do
    fault = :atomics.new(1, [])
    :atomics.put(fault, 1, enabled)

    scanner =
      start_supervised!({SourceScanner, article: f.article, target: f.target, fault: fault})

    recovery =
      start_supervised!({AnalysisRecovery, target: f.target, cutoff: f.closed, poll_ms: 50})

    {scanner, recovery, fault}
  end

  defp tick, do: System.monotonic_time(:millisecond)

  defp observe(f, scanner, recovery) do
    events = source(f.article)

    preview =
      Bg.one(
        from(p in "a0_boundary_previews",
          where: p.article_id == type(^f.article, Ecto.UUID),
          select: %{requested: p.requested, applied: p.applied}
        )
      )

    todo =
      Bg.aggregate(
        from(t in "a0_boundary_todos",
          where: t.article_id == type(^f.article, Ecto.UUID) and not t.done
        ),
        :count
      )

    stats =
      Bg.exists?(
        from(s in "a0_boundary_stats", where: s.article_id == type(^f.article, Ecto.UUID))
      )

    cutoff =
      if events == [], do: f.closed + 1, else: Enum.max(Enum.map(events, &A.hour(&1.at))) + 1

    {:ok, current} = S.read(f.article, f.target, cutoff)
    {:ok, closed} = S.read(f.article, f.target, f.closed)
    {:ok, progress} = A.recovery_status(f.target)

    %{
      at_ms: tick(),
      events: events,
      dispatch_done: events != [] and Enum.all?(events, & &1.dispatched),
      projection_done:
        stats and todo == 0 and preview != nil and preview.applied == preview.requested,
      stats_pending: todo,
      preview: preview,
      source_pending: S.pending(f.article, f.target),
      analysis_pending: A.pending(f.target),
      ledger: ledger(f.target),
      current: current,
      closed: closed,
      progress: progress,
      scanner: SourceScanner.metrics(scanner),
      recovery: AnalysisRecovery.metrics(recovery)
    }
  end

  defp complete?(snap, n) do
    length(snap.events) == n and snap.dispatch_done and snap.projection_done and
      snap.source_pending == 0 and snap.analysis_pending == 0 and length(snap.ledger) == n and
      Enum.all?(snap.ledger, & &1.consumed) and snap.current.status == :complete and
      snap.closed.status == :complete and snap.progress.published_until != nil
  end

  defp await(f, scanner, recovery, n, label, predicate) do
    await_until(f, scanner, recovery, n, label, predicate, tick() + 15_000)
  end

  defp await_until(f, scanner, recovery, n, label, predicate, deadline) do
    snap = observe(f, scanner, recovery)
    log_observation(label, snap)

    cond do
      length(snap.events) == n and predicate.(snap) ->
        snap

      tick() >= deadline ->
        flunk("timeout: #{label}; last observation saved")

      true ->
        Process.sleep(50)
        await_until(f, scanner, recovery, n, label, predicate, deadline)
    end
  end

  defp stable(f, scanner, recovery, observed, label) do
    original =
      projection(
        f.article,
        Enum.map(
          Bg.one!(
            from(p in "a0_boundary_previews",
              where: p.article_id == type(^f.article, Ecto.UUID),
              select: p.members
            )
          ),
          & &1["user_id"]
        )
      )

    until = tick() + 400

    observed_after =
      await_until(
        f,
        scanner,
        recovery,
        length(observed.events),
        label <> "-idle",
        fn snap -> tick() >= until and snap.scanner.idle > observed.scanner.idle end,
        tick() + 3000
      )

    assert observed_after.ledger == observed.ledger
    assert observed_after.scanner.transferred == observed.scanner.transferred
    assert observed_after.events == observed.events
    assert observed_after.recovery.consumed == observed.recovery.consumed
    assert projection(f.article, Enum.map(original.preview.members, & &1["user_id"])) == original
    observed_after
  end

  defp verify(f, commands, members, observed) do
    events = observed.events
    assert length(events) == length(commands)

    assert Enum.map(events, &{&1.ref, &1.actor, &1.action}) ==
             Enum.map(commands, &{&1.ref, &1.actor, &1.action})

    assert length(Enum.uniq_by(events, & &1.id)) == length(events)

    expected =
      Enum.map(events, fn e ->
        %{
          id: e.id,
          hour: A.hour(e.at),
          delta: if(e.action == "add", do: 1, else: -1),
          consumed: true
        }
      end)

    assert Enum.sort(observed.ledger) == Enum.sort(expected)

    totals =
      expected
      |> Enum.group_by(& &1.hour)
      |> Enum.map(fn {hour, es} ->
        adds = Enum.count(es, &(&1.delta == 1))
        removes = length(es) - adds
        %{hour: hour, adds: adds, removes: removes, net: adds - removes}
      end)

    actual =
      AR.all(
        from(h in "a0_analysis_hours",
          where: h.target_id == ^f.target,
          select: %{hour: h.hour, adds: h.adds, removes: h.removes, net: h.net}
        )
      )

    assert Enum.sort(actual) == Enum.sort(totals)
    assert observed.current.value == length(members)
    assert observed.closed.value == 0 and observed.progress.published_until == f.closed
    assert observed.progress.dirty_from == nil
    %{hours: actual, projection: projection(f.article, members), closed_cutoff: f.closed}
  end

  defp jobs do
    Bg.all(
      from(j in Oban.Job,
        where: j.queue in ["a0_boundary_dispatch", "a0_boundary_stats", "a0_boundary_preview"],
        group_by: [j.queue, j.state],
        select: %{queue: j.queue, state: j.state, count: count(j.id), attempts: sum(j.attempt)}
      ),
      prefix: InteractionA0.Runtime.jobs_prefix()
    )
  end

  defp log_observation(label, snap) do
    File.write!(
      Path.join(System.fetch_env!("A0_P41_REPORT"), label <> ".ndjson"),
      Jason.encode!(snap) <> "\n",
      [:append]
    )
  end

  defp source(article) do
    Repo.all(
      from(e in "a0_boundary_events",
        where: e.article_id == type(^article, Ecto.UUID),
        order_by: e.id,
        select: %{
          id: type(e.event_id, Ecto.UUID),
          ref: type(e.operation_ref, Ecto.UUID),
          actor: e.actor_id,
          action: e.action,
          at: type(e.occurred_at, :utc_datetime_usec),
          dispatched: e.dispatched
        }
      )
    )
  end

  defp ledger(target) do
    AR.all(
      from(e in "a0_analysis_events",
        where: e.target_id == ^target,
        order_by: e.id,
        select: %{
          id: type(e.event_id, Ecto.UUID),
          hour: e.hour,
          delta: e.delta,
          consumed: e.consumed
        }
      )
    )
  end

  defp projection(article, members) do
    fact = Repo.all(from(f in ArticleUpvote, where: f.article_id == ^article, select: f.user_id))
    assert Enum.sort(fact) == Enum.sort(members)

    stats =
      Bg.one!(
        from(s in "a0_boundary_stats",
          where: s.article_id == type(^article, Ecto.UUID),
          select: %{
            count: s.count,
            cardinality: fragment("rb64_cardinality(?)", s.user_ids),
            members: fragment("rb64_to_array(?)", s.user_ids),
            revision: s.revision
          }
        )
      )

    assert stats.cardinality == length(members)
    assert stats.count == length(members) and Enum.sort(stats.members) == Enum.sort(members)

    preview =
      Bg.one!(
        from(p in "a0_boundary_previews",
          where: p.article_id == type(^article, Ecto.UUID),
          select: %{
            members: p.members,
            requested: p.requested,
            applied: p.applied,
            revision: p.revision
          }
        )
      )

    assert Enum.map(preview.members, & &1["user_id"]) == members
    assert preview.requested == preview.applied

    pending =
      Bg.aggregate(
        from(t in "a0_boundary_todos",
          where: t.article_id == type(^article, Ecto.UUID) and not t.done
        ),
        :count
      )

    assert pending == 0

    %{
      stats: stats,
      preview: preview,
      pending: pending,
      stats_publications:
        Bg.aggregate(
          from(p in "a0_boundary_publication_events",
            where: p.article_id == type(^article, Ecto.UUID)
          ),
          :count
        ),
      preview_publications:
        Bg.aggregate(
          from(p in "a0_boundary_preview_publication_events",
            where: p.article_id == type(^article, Ecto.UUID)
          ),
          :count
        )
    }
  end

  defp request(
         f,
         actor,
         operation,
         id \\ Ecto.UUID.generate(),
         outcome \\ "CHANGED",
         active \\ nil
       ) do
    active = if is_nil(active), do: operation == :add, else: active
    name = if operation == :add, do: "UpvotePost", else: "UndoUpvotePost"
    field = if operation == :add, do: "upvotePost", else: "undoUpvotePost"

    started_ms = tick()

    body =
      simu_conn(:user, actor)
      |> put_private(:a0_group, :g4)
      |> put_private(:d12_variant, :fact_fused)
      |> post("/graphql", %{
        query:
          File.read!(Path.join(System.fetch_env!("SCENARIO_GRAPHQL_DIR"), name <> ".graphql")),
        operationName: name,
        variables: %{article: f.path, commandId: id}
      })
      |> json_response(200)

    confirmed_ms = tick()
    assert body["errors"] in [nil, []], inspect(body["errors"])
    result = body["data"][field]
    assert result["commandId"] == id and result["reactionOutcome"] == outcome
    assert result["interactionState"]["viewerHasUpvoted"] == active

    assert Repo.exists?(
             from(v in ArticleUpvote,
               where: v.article_id == ^f.article and v.user_id == ^actor.id
             )
           ) == active

    receipt = Repo.one!(from(r in CMS.Model.CommandReceipt, where: r.command_id == ^id))
    assert receipt.confirmation["data"]["outcome"] == String.downcase(outcome)
    assert receipt.confirmation["data"]["target_id"] == f.article

    %{
      started_ms: started_ms,
      confirmed_ms: confirmed_ms,
      command: id,
      actor: actor.id,
      ref: receipt.operation_ref,
      action: Atom.to_string(operation),
      outcome: outcome,
      confirmation: receipt.confirmation,
      active: active
    }
  end

  defp fixture do
    users =
      for _ <- 1..4 do
        key = Ecto.UUID.generate() |> String.replace("-", "")

        {:ok, user} =
          db_insert(
            :user,
            mock_attrs(:user, %{
              login: "p41" <> String.slice(key, 0, 16),
              email: key <> "@example.test"
            })
          )

        user
      end

    [owner | actors] = users
    {:ok, community} = mock_community(owner)
    {_, article, _, _} = mock_article(:post, community, owner)
    binding = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)
    target = System.system_time(:microsecond)
    closed = A.hour(DateTime.utc_now())
    A.init(target, closed - 1)

    %{
      article: article.id,
      target: target,
      closed: closed,
      actors: actors,
      path: %{community: community.slug, thread: "POST", innerId: to_string(binding.inner_id)}
    }
  end

  defp record(name, data) do
    File.write!(
      Path.join(System.fetch_env!("A0_P41_REPORT"), name <> ".json"),
      Jason.encode!(data) <> "\n"
    )
  end
end
