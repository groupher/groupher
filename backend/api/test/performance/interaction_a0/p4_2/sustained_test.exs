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
  "../../../../../../scripts/experiments/interaction-a0/p4-2/analysis-batch.exs",
  __DIR__
)

Code.require_file("../../../../../../scripts/experiments/interaction-a0/p4-2/cost.exs", __DIR__)

Code.require_file(
  "../../../../../../scripts/experiments/interaction-a0/test-response.exs",
  __DIR__
)

defmodule InteractionA0.P42Test do
  use ExUnit.Case, async: false
  import Ecto.Query
  import Phoenix.ConnTest
  import Plug.Conn
  import GroupherServer.Support.Factory
  import GroupherServer.Test.ConnSimulator
  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.{ArticleBinding, ArticleUpvote, CommandReceipt}
  alias InteractionA0.AnalysisRepo, as: AR
  alias InteractionA0.BackgroundRepo, as: Bg
  alias InteractionA0.P42.{AnalysisBatch, Cost}
  alias InteractionA0.Analysis, as: A
  @endpoint InteractionA0.Diagnostics.Endpoint
  @moduletag :performance
  @moduletag skip:
               System.get_env("TEST_REF_ISOLATED") != "1" or
                 System.get_env("A0_P42") != "1"
  @moduletag timeout: 900_000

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

    :ok
  end

  test "fixed lanes and independent automatic consumers" do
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
    count = String.to_integer(System.fetch_env!("A0_P42_TARGETS"))
    preflight = System.fetch_env!("A0_P42_MODE") == "preflight"
    f = fixture(count)
    scanner = start_supervised!({AnalysisBatch, mapping: f.mapping, cursor: f.cursor})

    docs =
      Map.new(["UpvotePost", "UndoUpvotePost"], fn op ->
        {op, File.read!(Path.join(System.fetch_env!("SCENARIO_GRAPHQL_DIR"), op <> ".graphql"))}
      end)

    # Identical 64 prewarm intents in both scenarios, actor 0; per-pair state retained.
    {warm, initial} =
      Enum.reduce(0..63, {[], %{}}, fn i, {rows, states} ->
        target = Enum.at(f.articles, rem(i, count))
        active = Map.get(states, target.id, false)
        row = issue(target, hd(f.actors), active, docs)
        assert row.ok
        {[row | rows], Map.put(states, target.id, not active)}
      end)

    warm = Enum.reverse(warm)
    assert await_clear(f, scanner, now() + 60_000_000).pending_units == 0
    baseline = snapshot(f, scanner)
    baseline_publications = publications(f.ids)
    baseline_jobs = jobs()

    # Preflight uses the same runner, finite 64+64 functional changes, with no formal timing marker.
    config = %{
      preflight: preflight,
      target_count: count,
      warmup: warm,
      initial_states: initial,
      initial_business: baseline_business(f),
      mapping: f.mapping,
      actors: Enum.map(f.actors, & &1.id),
      baseline: baseline,
      baseline_publications: baseline_publications,
      baseline_jobs: baseline_jobs
    }

    write("baseline.json", config)
    counters = :counters.new(4, [:write_concurrency])
    stop = :atomics.new(1, [])
    sampled = :ets.new(:p42_sampled, [:set, :public, write_concurrency: true])
    session = Cost.start()

    if preflight do
      Cost.phase(session, :idle_preflight)
      Process.sleep(300)
      Cost.phase(session, :pressure_and_frontend_drain)
    end

    on_exit(fn -> Cost.cancel(session) end)
    started = now()
    deadline = started + 300_000_000

    unless preflight,
      do:
        write("formal-start.json", %{
          started_us: started,
          deadline_us: deadline,
          wall: DateTime.utc_now(),
          duration_us: 300_000_000
        })

    # Per-lane append-only streams prevent holding large request arrays until the drain starts.
    tasks =
      Enum.with_index(f.actors)
      |> Enum.map(fn {actor, lane} ->
        Task.async(fn ->
          {:ok, file} =
            File.open(path("lane-#{lane}.ndjson"), [
              :write,
              :binary,
              :raw,
              {:delayed_write, 65536, 100}
            ])

          try do
            lane_loop(
              f.articles,
              actor,
              lane,
              if(lane == 0, do: initial, else: %{}),
              docs,
              deadline,
              preflight,
              0,
              file,
              counters,
              stop,
              sampled
            )
          after
            File.close(file)
            :counters.add(counters, 4, 1)
          end
        end)
      end)

    # Observe from the input deadline independently of awaiting the tail tasks and offline evidence.
    observed =
      observe_window(f, scanner, counters, stop, sampled, session, started, deadline, preflight)

    lanes = Enum.map(tasks, &Task.await(&1, 60_000))
    Cost.probe(fn -> observe_samples(sampled) end)

    for {_, row, seen} <- :ets.tab2list(sampled),
        do: append("visibility-censored.ndjson", Map.merge(row, seen))

    costs = Cost.finish(session)
    # Stop the experimental background scanner before the expensive whole-window readback.
    stop_supervised!(AnalysisBatch)
    stop_supervised!(InteractionA0.BackgroundScanner)
    stop_supervised!(:a0_boundary_oban)
    final_jobs = jobs()
    final_publications = publications(f.ids)
    evidence = reconcile(f, warm, lanes)

    report = %{
      preflight: preflight,
      started_us: started,
      deadline_us: deadline,
      duration_us: if(preflight, do: nil, else: 300_000_000),
      observation: observed,
      lanes: lanes,
      totals: %{
        sent: :counters.get(counters, 1),
        changes: :counters.get(counters, 2),
        errors: :counters.get(counters, 3)
      },
      baseline: baseline,
      costs: costs,
      baseline_jobs: baseline_jobs,
      final_jobs: final_jobs,
      baseline_publications: baseline_publications,
      final_publications: final_publications,
      correctness: evidence
    }

    write("report.json", report)
    assert report.totals.errors == 0
    assert report.totals.sent == report.totals.changes

    assert evidence.source_valid and evidence.content_errors == 0,
           "command/source or ledger identity discrepancy"

    if observed.drain_us != nil,
      do: assert(evidence.valid, "completed consumer projection discrepancy")

    assert Enum.all?(lanes, &(&1.mailbox <= 2))
    if preflight, do: assert(observed.final.pending_units == 0)
  end

  defp lane_loop(
         articles,
         actor,
         lane,
         states,
         docs,
         deadline,
         preflight,
         i,
         file,
         counters,
         stop,
         sampled
       ) do
    limit = if preflight, do: 6, else: 1_000_000_000

    if i < limit and (preflight or now() < deadline) and :atomics.get(stop, 1) == 0 do
      target = Enum.at(articles, rem(i + lane, length(articles)))
      active = Map.get(states, target.id, false)
      :counters.add(counters, 1, 1)
      row = issue(target, actor, active, docs)
      IO.binwrite(file, Jason.encode!(row) <> "\n")
      if rem(i, 100) == 0 and row.ok, do: :ets.insert(sampled, {row.command_id, row, %{}})
      :counters.add(counters, if(row.ok, do: 2, else: 3), 1)
      if not row.ok, do: :atomics.put(stop, 1, 1)

      lane_loop(
        articles,
        actor,
        lane,
        Map.put(states, target.id, if(row.ok, do: not active, else: active)),
        docs,
        deadline,
        preflight,
        i + 1,
        file,
        counters,
        stop,
        sampled
      )
    else
      %{
        actor: actor.id,
        lane: lane,
        issued: i,
        states: states,
        finished_us: now(),
        mailbox: elem(Process.info(self(), :message_queue_len), 1),
        memory: elem(Process.info(self(), :memory), 1)
      }
    end
  end

  defp issue(target, actor, active, docs) do
    name = if active, do: "UndoUpvotePost", else: "UpvotePost"
    field = if active, do: "undoUpvotePost", else: "upvotePost"
    command = Ecto.UUID.generate()
    started = now()

    row = %{
      command_id: command,
      actor: actor.id,
      article: target.id,
      action: if(active, do: "remove", else: "add"),
      started_us: started
    }

    try do
      body =
        simu_conn(:user, actor)
        |> put_private(:a0_group, :g4)
        |> put_private(:d12_variant, :fact_fused)
        |> post("/graphql", %{
          query: docs[name],
          operationName: name,
          variables: %{article: target.path, commandId: command}
        })
        |> InteractionA0.TestResponse.consume()
        |> json_response(200)

      result = get_in(body, ["data", field])

      ok =
        body["errors"] in [nil, []] and is_map(result) and result["commandId"] == command and
          result["reactionOutcome"] == "CHANGED" and
          get_in(result, ["interactionState", "viewerHasUpvoted"]) == not active

      Map.merge(row, %{
        ok: ok,
        finished_us: now(),
        outcome: if(result, do: result["reactionOutcome"]),
        error: if(ok, do: nil, else: "graphql_or_confirmation")
      })
    rescue
      error ->
        Map.merge(row, %{
          ok: false,
          finished_us: now(),
          outcome: nil,
          error: inspect(error.__struct__)
        })
    end
  end

  defp observe_window(f, scanner, counters, stop, sampled, session, started, deadline, preflight) do
    observe_loop(f, scanner, counters, stop, sampled, session, started, deadline, preflight, nil)
  end

  defp observe_loop(
         f,
         scanner,
         counters,
         stop,
         sampled,
         session,
         started,
         deadline,
         preflight,
         cutoff
       ) do
    at = now()
    ended = :counters.get(counters, 4) == 24

    cutoff =
      if cutoff,
        do: cutoff,
        else:
          if(
            (preflight and ended) or (not preflight and at >= deadline) or
              :atomics.get(stop, 1) == 1,
            do: if(preflight or at < deadline, do: at, else: deadline)
          )

    if cutoff, do: Cost.phase(session, :stop_input_and_drain)

    snap =
      Cost.probe(fn ->
        result = snapshot(f, scanner)
        observe_samples(sampled)
        result
      end)

    finished = now()

    append(
      "samples.ndjson",
      Map.merge(snap, %{
        at_us: finished,
        elapsed_us: finished - started,
        probe_us: finished - at,
        started: :counters.get(counters, 1),
        changed: :counters.get(counters, 2),
        failed: :counters.get(counters, 3),
        lanes_finished: :counters.get(counters, 4),
        phase: if(cutoff, do: "drain", else: "input")
      })
    )

    cond do
      cutoff && ended && snap.pending_units == 0 ->
        %{cutoff_us: cutoff, first_clear_us: finished, drain_us: finished - cutoff, final: snap}

      cutoff && finished >= cutoff + 60_000_000 ->
        %{
          cutoff_us: cutoff,
          first_clear_us: nil,
          drain_us: nil,
          observed_us: finished - cutoff,
          final: snap
        }

      true ->
        delay = if cutoff, do: 100, else: min(1000, max(1, div(deadline - finished, 1000)))
        Process.sleep(delay)

        observe_loop(
          f,
          scanner,
          counters,
          stop,
          sampled,
          session,
          started,
          deadline,
          preflight,
          cutoff
        )
    end
  end

  defp await_clear(f, scanner, deadline) do
    s = snapshot(f, scanner)

    if s.pending_units == 0 or now() >= deadline do
      s
    else
      Process.sleep(50)
      await_clear(f, scanner, deadline)
    end
  end

  defp snapshot(f, scanner) do
    m = AnalysisBatch.metrics(scanner)
    ids = Enum.map(f.ids, &Ecto.UUID.dump!/1)

    source =
      Repo.all(
        from(e in "a0_boundary_events",
          where: e.article_id in ^ids and not e.dispatched,
          group_by: e.article_id,
          select: %{
            article: type(e.article_id, Ecto.UUID),
            count: count(),
            oldest: type(min(e.occurred_at), :utc_datetime_usec)
          }
        )
      )

    stats =
      Repo.all(
        from(t in "a0_boundary_todos",
          join: e in "a0_boundary_events",
          on: e.id == t.event_id,
          where: t.article_id in ^ids and not t.done,
          group_by: t.article_id,
          select: %{
            article: type(t.article_id, Ecto.UUID),
            count: count(),
            oldest: type(min(e.occurred_at), :utc_datetime_usec)
          }
        )
      )

    preview =
      Repo.all(
        from(p in "a0_boundary_previews",
          where: p.article_id in ^ids and p.requested > p.applied,
          select: %{
            article: type(p.article_id, Ecto.UUID),
            count: 1,
            oldest: type(p.oldest_at, :utc_datetime_usec)
          }
        )
      )

    unhanded =
      Repo.all(
        from(e in "a0_boundary_events",
          where: e.article_id in ^ids and (e.id > ^m.cursor or e.id in ^m.gaps),
          group_by: e.article_id,
          select: %{
            article: type(e.article_id, Ecto.UUID),
            count: count(),
            oldest: type(min(e.occurred_at), :utc_datetime_usec)
          }
        )
      )

    targets = Map.values(f.mapping)

    aggregate =
      AR.all(
        from(a in "a0_analysis_events",
          join: e in "a0_boundary_events",
          on: e.event_id == a.event_id,
          where: a.target_id in ^targets and not a.consumed,
          group_by: e.article_id,
          select: %{
            article: type(e.article_id, Ecto.UUID),
            count: count(),
            oldest: type(min(e.occurred_at), :utc_datetime_usec)
          }
        )
      )

    cutoff = A.hour(DateTime.utc_now())

    job_pending =
      Bg.aggregate(
        from(j in Oban.Job,
          where:
            j.queue in ["a0_boundary_dispatch", "a0_boundary_stats", "a0_boundary_preview"] and
              j.state in ["available", "scheduled", "executing", "retryable"]
        ),
        :count,
        prefix: InteractionA0.Runtime.jobs_prefix()
      )

    checkpoint_due =
      AR.aggregate(
        from(p in "a0_analysis_progress",
          where:
            p.target_id in ^targets and
              (is_nil(p.published_until) or p.published_until < ^cutoff or p.dirty_from < ^cutoff)
        ),
        :count
      )

    stages = %{
      dispatcher: source,
      stats: stats,
      preview: preview,
      analysis_unhanded: unhanded,
      analysis_aggregate: aggregate
    }

    by_stage =
      Map.new(stages, fn {key, rows} ->
        {key,
         %{
           count: Enum.sum(Enum.map(rows, & &1.count)),
           oldest_ms:
             Enum.max(
               Enum.map(
                 rows,
                 &max(0, DateTime.diff(DateTime.utc_now(), &1.oldest, :millisecond))
               ),
               fn -> 0 end
             ),
           targets: rows
         }}
      end)

    %{
      stages: by_stage,
      pending_units:
        Enum.sum(Enum.map(by_stage, fn {_, v} -> v.count end)) + checkpoint_due + job_pending,
      jobs_pending: job_pending,
      checkpoint_due: checkpoint_due,
      max_oldest_ms: Enum.max(Enum.map(by_stage, fn {_, v} -> v.oldest_ms end)),
      analysis: m,
      observed_at: DateTime.utc_now()
    }
  end

  defp observe_samples(table) do
    pending = :ets.tab2list(table)
    ids = Enum.map(pending, &elem(&1, 0))

    if ids != [] do
      rows =
        Repo.all(
          from(r in CommandReceipt,
            join: e in "a0_boundary_events",
            on: e.operation_ref == r.operation_ref,
            left_join: t in "a0_boundary_todos",
            on: t.event_id == e.id,
            left_join: a in "a0_analysis_events",
            on: a.event_id == e.event_id,
            where: r.command_id in ^ids,
            select: {r.command_id, type(e.event_id, Ecto.UUID), t.done, a.consumed}
          )
        )

      at = now()

      observations =
        Map.new(rows, fn {id, event, done, consumed} -> {id, {event, done, consumed}} end)

      for {id, row, seen} <- pending do
        case observations[id] do
          {event, done, consumed} ->
            seen = Map.put_new(seen, :event, event)
            seen = if done, do: Map.put_new(seen, :stats_observed_us, at), else: seen

            seen =
              if not is_nil(consumed), do: Map.put_new(seen, :handoff_observed_us, at), else: seen

            seen = if consumed, do: Map.put_new(seen, :aggregate_observed_us, at), else: seen

            if Map.has_key?(seen, :stats_observed_us) and
                 Map.has_key?(seen, :aggregate_observed_us) do
              append("visibility.ndjson", Map.merge(row, seen))
              :ets.delete(table, id)
            else
              :ets.insert(table, {id, row, seen})
            end

          nil ->
            :ok
        end
      end
    end
  end

  defp fixture(count) do
    owner = user()
    {:ok, community} = mock_community(owner)

    articles =
      for _ <- 1..count do
        {_, article, _, _} = mock_article(:post, community, owner)
        binding = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)

        %{
          id: article.id,
          path: %{community: community.slug, thread: "POST", innerId: to_string(binding.inner_id)}
        }
      end

    ids = Enum.map(articles, & &1.id)
    base = System.system_time(:microsecond)
    mapping = Map.new(Enum.with_index(ids), fn {id, i} -> {id, base + i} end)
    for {_id, target} <- mapping, do: A.init(target, A.hour(DateTime.utc_now()) - 1)
    cursor = Repo.one(from(e in "a0_boundary_events", select: coalesce(max(e.id), 0)))

    %{
      articles: articles,
      ids: ids,
      actors: for(_ <- 1..24, do: user()),
      mapping: mapping,
      cursor: cursor
    }
  end

  defp user do
    k = Ecto.UUID.generate() |> String.replace("-", "")

    {:ok, u} =
      db_insert(
        :user,
        mock_attrs(:user, %{login: "p42" <> String.slice(k, 0, 16), email: k <> "@example.test"})
      )

    u
  end

  defp publications(ids) do
    ids = Enum.map(ids, &Ecto.UUID.dump!/1)

    %{
      stats:
        Repo.all(
          from(p in "a0_boundary_publication_events",
            where: p.article_id in ^ids,
            group_by: p.article_id,
            select: %{
              article: type(p.article_id, Ecto.UUID),
              count: count(),
              revision: max(p.revision)
            }
          )
        ),
      preview:
        Repo.all(
          from(p in "a0_boundary_preview_publication_events",
            where: p.article_id in ^ids,
            group_by: p.article_id,
            select: %{
              article: type(p.article_id, Ecto.UUID),
              count: count(),
              generation: max(p.generation)
            }
          )
        )
    }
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

  defp baseline_business(f) do
    for article <- f.ids do
      target = f.mapping[article]

      fact =
        Repo.all(from(v in ArticleUpvote, where: v.article_id == ^article, select: v.user_id))

      stats =
        Repo.one(
          from(s in "a0_boundary_stats",
            where: s.article_id == type(^article, Ecto.UUID),
            select: %{
              count: s.count,
              revision: s.revision,
              members: fragment("rb64_to_array(?)", s.user_ids)
            }
          )
        )

      preview =
        Repo.one(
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

      ledger =
        AR.all(
          from(e in "a0_analysis_events",
            where: e.target_id == ^target,
            select: %{
              event: type(e.event_id, Ecto.UUID),
              hour: e.hour,
              delta: e.delta,
              consumed: e.consumed
            }
          )
        )

      {:ok, progress} = A.recovery_status(target)

      %{
        article: article,
        fact: fact,
        stats: stats,
        preview: preview,
        ledger: ledger,
        progress: progress
      }
    end
  end

  defp reconcile(f, warm, lanes) do
    attempts =
      Stream.concat(
        warm,
        Stream.flat_map(lanes, fn lane ->
          File.stream!(path("lane-#{lane.lane}.ndjson"))
          |> Stream.map(&Jason.decode!(&1, keys: :atoms))
        end)
      )

    {checked, errors, source_errors, content_errors, expected_hours} =
      attempts
      |> Stream.chunk_every(500)
      |> Enum.reduce({0, 0, 0, 0, %{}}, fn batch,
                                           {n, errors, source_errors, content_errors, hours} ->
        ids = Enum.map(batch, & &1.command_id)

        rows =
          Repo.all(
            from(r in CommandReceipt,
              join: e in "a0_boundary_events",
              on: e.operation_ref == r.operation_ref,
              left_join: a in "a0_analysis_events",
              on: a.event_id == e.event_id,
              where: r.command_id in ^ids,
              select: %{
                command: r.command_id,
                confirmation: r.confirmation,
                initiator: r.initiator_key,
                ref: r.operation_ref,
                event: type(e.event_id, Ecto.UUID),
                article: type(e.article_id, Ecto.UUID),
                actor: e.actor_id,
                action: e.action,
                at: type(e.occurred_at, :utc_datetime_usec),
                dispatched: e.dispatched,
                target: a.target_id,
                hour: a.hour,
                delta: a.delta,
                consumed: a.consumed
              }
            )
          )

        by_id = Enum.group_by(rows, & &1.command)

        Enum.reduce(batch, {n, errors, source_errors, content_errors, hours}, fn req,
                                                                                 {n, errors,
                                                                                  source_errors,
                                                                                  content_errors,
                                                                                  hours} ->
          indexed = Map.get(by_id, req.command_id, [])

          case indexed do
            [r] ->
              delta = if req.action == "add", do: 1, else: -1

              source_valid =
                req.ok and r.confirmation["data"]["outcome"] == "changed" and
                  r.confirmation["data"]["target_id"] == req.article and
                  r.actor == req.actor and r.initiator == to_string(req.actor) and
                  r.article == req.article and r.action == req.action

              content_valid =
                is_nil(r.target) or
                  (r.target == f.mapping[req.article] and
                     r.hour == A.hour(r.at) and r.delta == delta)

              valid =
                source_valid and content_valid and r.dispatched and r.target != nil and
                  r.consumed == true

              append(
                "reconciled.ndjson",
                Map.merge(r, %{
                  valid: valid,
                  source_valid: source_valid,
                  content_valid: content_valid
                })
              )

              key = {f.mapping[req.article], A.hour(r.at)}

              hours =
                Map.update(
                  hours,
                  key,
                  {if(delta == 1, do: 1, else: 0), if(delta == -1, do: 1, else: 0)},
                  fn {a, b} ->
                    {a + if(delta == 1, do: 1, else: 0), b + if(delta == -1, do: 1, else: 0)}
                  end
                )

              {n + 1, errors + if(valid, do: 0, else: 1),
               source_errors + if(source_valid, do: 0, else: 1),
               content_errors + if(content_valid, do: 0, else: 1), hours}

            _ ->
              append("reconcile-errors.ndjson", %{
                command: req.command_id,
                matched: length(indexed)
              })

              {n + 1, errors + 1, source_errors + 1, content_errors, hours}
          end
        end)
      end)

    targets = Map.values(f.mapping)
    ids = Enum.map(f.ids, &Ecto.UUID.dump!/1)
    ledger = AR.aggregate(from(e in "a0_analysis_events", where: e.target_id in ^targets), :count)
    source = Repo.aggregate(from(e in "a0_boundary_events", where: e.article_id in ^ids), :count)

    actual_hours =
      AR.all(
        from(h in "a0_analysis_hours",
          where: h.target_id in ^targets,
          select: {h.target_id, h.hour, h.adds, h.removes, h.net}
        )
      )

    actual_map = Map.new(actual_hours, fn {t, h, a, r, n} -> {{t, h}, {a, r, n}} end)
    hours_valid = Map.new(expected_hours, fn {k, {a, r}} -> {k, {a, r, a - r}} end) == actual_map

    projections =
      for target <- f.ids do
        expected =
          Repo.all(
            from(v in ArticleUpvote,
              where: v.article_id == ^target,
              select: v.user_id,
              order_by: v.user_id
            )
          )

        lane_expected =
          lanes
          |> Enum.filter(&Map.get(&1.states, target, false))
          |> Enum.map(& &1.actor)
          |> Enum.sort()

        stats =
          Repo.one(
            from(s in "a0_boundary_stats",
              where: s.article_id == type(^target, Ecto.UUID),
              select: %{
                count: s.count,
                cardinality: fragment("rb64_cardinality(?)", s.user_ids),
                members: fragment("rb64_to_array(?)", s.user_ids)
              }
            )
          )

        key =
          struct!(CMS.Interactions.Model.MemberPreviewBatch, article_id: target, type: :upvote)

        {:ok, users} = CMS.Interactions.MemberPreviews.Projection.members(key)

        preview =
          Repo.one(
            from(p in "a0_boundary_previews",
              where: p.article_id == type(^target, Ecto.UUID),
              select: %{members: p.members, requested: p.requested, applied: p.applied}
            )
          )

        analysis_target = f.mapping[target]
        closed_cutoff = A.hour(DateTime.utc_now())
        {:ok, closed} = InteractionA0.AnalysisSource.read(target, analysis_target, closed_cutoff)

        {:ok, current} =
          InteractionA0.AnalysisSource.read(target, analysis_target, closed_cutoff + 1)

        {:ok, progress} = A.recovery_status(analysis_target)

        closed_expected =
          Enum.reduce(expected_hours, 0, fn {{id, h}, {a, r}}, sum ->
            if id == analysis_target and h < closed_cutoff, do: sum + a - r, else: sum
          end)

        analysis_valid =
          current.status == :complete and current.value == length(expected) and
            closed.status == :complete and closed.value == closed_expected and
            progress.published_until == closed_cutoff and is_nil(progress.dirty_from)

        valid =
          analysis_valid and stats != nil and preview != nil and stats.count == length(expected) and
            stats.cardinality == length(expected) and
            stats.members == expected and
            lane_expected == expected and
            Enum.map(preview.members, & &1["user_id"]) == Enum.map(users, & &1.user_id) and
            preview.requested == preview.applied

        %{
          article: target,
          valid: valid,
          expected: expected,
          lane_expected: lane_expected,
          stats: stats,
          preview: preview,
          analysis: %{
            current: current,
            closed: closed,
            progress: progress,
            closed_cutoff: closed_cutoff,
            valid: analysis_valid
          }
        }
      end

    %{
      valid:
        errors == 0 and checked == ledger and checked == source and hours_valid and
          Enum.all?(projections, & &1.valid),
      checked: checked,
      errors: errors,
      source_valid: source_errors == 0 and checked == source,
      source_errors: source_errors,
      content_errors: content_errors,
      ledger: ledger,
      source: source,
      hours_valid: hours_valid,
      hours: actual_hours |> Enum.map(&Tuple.to_list/1),
      projections: projections
    }
  end

  defp path(file), do: Path.join(System.fetch_env!("A0_P42_REPORT"), file)
  defp write(file, value), do: File.write!(path(file), Jason.encode!(value) <> "\n")
  defp append(file, value), do: File.write!(path(file), Jason.encode!(value) <> "\n", [:append])
  defp now, do: System.monotonic_time(:microsecond)
end
