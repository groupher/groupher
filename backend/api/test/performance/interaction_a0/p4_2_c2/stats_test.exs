for file <- [
      "boundary.exs",
      "runtime.exs",
      "core-architecture/paths.exs",
      "test-response.exs",
      "p4-2-publication/coverage.exs",
      "p4-2-publication/publisher.exs",
      "p4-2-publication/scoped-background.exs",
      "p4-2-c2/stats.exs",
      "p4-2-c2/coverage.exs",
      "p4-2-c2/worker.exs"
    ] do
  Code.require_file("../../../../../../scripts/experiments/interaction-a0/" <> file, __DIR__)
end

defmodule InteractionA0.P42C2Test do
  use ExUnit.Case, async: false
  import Ecto.Query
  import Phoenix.ConnTest
  import Plug.Conn
  import GroupherServer.Support.Factory
  import GroupherServer.Test.ConnSimulator
  alias GroupherServer.{Repo, CMS}
  alias CMS.Model.{ArticleBinding, ArticleUpvote, CommandReceipt}
  alias InteractionA0.BackgroundRepo, as: Bg
  alias InteractionA0.P42Publication.{Coverage, Publisher, ScopedBackground}
  alias InteractionA0.P42C2.{Stats, BackgroundScanner}
  alias InteractionA0.ConsumerProgress
  @endpoint InteractionA0.Diagnostics.Endpoint
  @moduletag :performance
  @moduletag skip:
               System.get_env("TEST_REF_ISOLATED") != "1" or
                 System.get_env("A0_C2_FOCUSED") != "1"
  @moduletag timeout: 180_000

  setup_all do
    assert Application.fetch_env!(:groupher_server, :managed_database_target)[:database] ==
             "groupher_groupher_d6af7f10_d6af7f107ce11860_test"

    {:ok, runtime} = InteractionA0.Runtime.prepare()
    on_exit(fn -> InteractionA0.Runtime.restore(runtime) end)
    :ok
  end

  setup do
    :ok = Coverage.start(25_000)
    on_exit(fn -> Coverage.stop() end)
    %{scope: "c2_" <> Integer.to_string(System.unique_integer([:positive]))}
  end

  test "real source, rollback split, late input and automatic recovery", %{scope: scope} do
    {articles, owner} = fixture(4)
    [a, b, c, d] = articles
    for {item, i} <- Enum.with_index(articles), do: issue(item, owner, false, scope, i * 100)
    issue(a, owner, true, scope, 400)
    assert {:ok, 5} = ScopedBackground.dispatch(raw(articles), 500, scope: scope)
    # Inject after all writes, prove the failed collection transaction has no partial effect.
    {results, split_cost} =
      measured(fn ->
        Stats.consume(Enum.reverse(Enum.map(articles, & &1.id)),
          scope: scope,
          before_commit: fn ids -> if b.id in ids, do: Bg.rollback(:forced) end
        )
      end)

    assert Enum.any?(results, &(&1.status == :single_fallback))
    assert Enum.any?(results, &(&1.status == :rolled_back and length(&1.targets) == 4))
    assert state(b.id).stats == nil and state(b.id).pending == 1
    assert state(b.id).failures == 1
    failed_generation = state(b.id).generation
    for item <- [a, c, d], do: assert_exact(item.id)
    # New committed change while same-target publication locks are held. Next Todo must survive.
    issue(c, owner, true, scope, 500)
    assert {:ok, 1} = ScopedBackground.dispatch(raw(articles), 500, scope: scope)
    parent = self()

    task =
      Task.async(fn ->
        Stats.consume([c.id, d.id],
          scope: scope,
          selected: fn _ ->
            send(parent, :locked)

            receive do
              :continue -> :ok
            after
              5000 -> raise "lock release timeout"
            end
          end
        )
      end)

    assert_receive :locked, 5000
    issue(c, owner, false, scope, 600)
    dispatch = Task.async(fn -> ScopedBackground.dispatch(raw(articles), 500, scope: scope) end)
    assert {:ok, 1} = Task.await(dispatch, 5000)
    second = Task.async(fn -> Stats.consume([c.id], scope: scope) end)
    assert Task.yield(second, 50) == nil
    send(task.pid, :continue)
    [first_result] = Task.await(task, 5000)
    [second_result] = Task.await(second, 5000)
    assert first_result.status == :committed and second_result.status == :committed
    [first_covered] = first_result.rows
    [second_covered] = second_result.rows
    assert length(first_covered.events) == 1 and length(second_covered.events) == 1

    assert first_covered.events != second_covered.events and
             second_covered.revision == first_covered.revision + 1

    assert state(c.id).pending == 0
    assert [%{status: :committed, rows: []}] = Stats.consume([c.id, d.id], scope: scope)

    # Force a missing projection with nonzero fence and a pending event, then repair via same collection path.
    issue(d, owner, true, scope, 700)
    Repo.delete_all(from(s in "a0_boundary_stats", where: s.article_id == ^Ecto.UUID.dump!(d.id)))
    assert {:ok, 1} = ScopedBackground.dispatch(raw(articles), 500, scope: scope)

    # All remaining effects are driven by real scheduler after last request, including the failed target.
    [dispatcher, stats, preview] = ScopedBackground.queues(scope)

    start_supervised!(
      {Oban,
       name: :a0_boundary_oban,
       repo: Bg,
       prefix: InteractionA0.Runtime.jobs_prefix(),
       queues: [{dispatcher, 1}, {stats, 2}, {preview, 1}],
       plugins: [],
       testing: :disabled}
    )

    start_supervised!({BackgroundScanner, articles: Enum.map(articles, & &1.id), scope: scope})
    wait(fn -> Enum.all?(articles, fn item -> state(item.id).pending == 0 end) end)
    for item <- articles, do: assert_exact(item.id)

    wait(fn ->
      Enum.all?(articles, fn item ->
        Repo.exists?(
          from(p in "a0_boundary_previews",
            where: p.article_id == ^Ecto.UUID.dump!(item.id) and p.requested == p.applied
          )
        )
      end)
    end)

    mapping = identities(raw(articles))

    wait(fn ->
      joined = InteractionA0.P42C2.Coverage.correlate(Coverage.rows(), mapping)
      length(joined) == 8 and Enum.all?(joined, &(&1.outcome == :covered))
    end)

    joined = InteractionA0.P42C2.Coverage.correlate(Enum.reverse(Coverage.rows()), mapping)

    assert Enum.all?(
             joined,
             &(&1.outcome == :covered and &1.anomaly == false and &1.mismatched_target == false and
                 Enum.all?(Map.values(&1.duplicates), fn n -> n == 0 end))
           )

    records = Coverage.rows()

    wrong =
      Enum.map(records, fn
        %{role: :stats_batch, payload: %{publications: pubs}} = row ->
          %{
            row
            | payload: %{publications: Enum.map(pubs, &%{&1 | article: Ecto.UUID.bingenerate()})}
          }

        row ->
          row
      end)

    assert Enum.any?(
             InteractionA0.P42C2.Coverage.correlate(wrong, mapping),
             &(&1.mismatched_target == true and &1.outcome == :unresolved)
           )

    assert Coverage.dropped() == 0
    assert state(b.id).failures == 1

    assert {:error, :stale_generation} =
             ConsumerProgress.record_failure("stats", b.id, failed_generation, :forced)

    assert state(b.id).failures == 1

    IO.inspect(
      %{
        split: results,
        split_cost: split_cost,
        samples: length(joined),
        coverage:
          Enum.map(
            joined,
            &%{
              event: &1.identity.event_id,
              revision: &1.stats.payload.revision,
              batch: &1.stats.sequence,
              commit: &1.stats.commit
            }
          ),
        dropped: Coverage.dropped()
      },
      label: "C2 correctness",
      limit: :infinity
    )
  end

  test "fixed 25-target finite capacity and independent 26th fairness, per-target bound and deletion",
       %{scope: scope} do
    {old, owner} = fixture(27)
    {candidate, _} = fixture(27)
    actors = [owner | for(_ <- 1..17, do: user())]

    # Isolated 501-event same-target cap, and a deleted fence with an independently healthy target.
    {limit_targets, _} = fixture(2)
    [limit_target, deleted] = limit_targets
    seed(limit_targets, actors, 501)
    for _ <- 1..3, do: ScopedBackground.dispatch(raw(limit_targets), 500, scope: scope)

    Repo.insert_all("a0_boundary_publications", [
      %{article_id: Ecto.UUID.dump!(deleted.id), deleted: true, revision: 1}
    ])

    {results, failure_cost} =
      measured(fn -> Stats.consume([limit_target.id, deleted.id], scope: scope) end)

    assert Enum.any?(results, &(&1.status == :single_fallback))
    assert state(deleted.id).stats == nil and state(deleted.id).pending == 501
    assert state(limit_target.id).pending == 1
    Stats.consume([limit_target.id], scope: scope)
    assert_exact(limit_target.id)
    assert state(limit_target.id).revision == 2

    IO.inspect(%{results: results, cost: failure_cost},
      label: "C2 cap deletion and split cost",
      limit: :infinity,
      printable_limit: :infinity
    )

    # Deterministic consumer-only precondition: actual Fact rows and reliable experimental Event identities.
    # 12 retained actors + six add/remove pairs = 24 events, 18 actors, 12 final members per target.
    initial_actor = user()

    for items <- [old, candidate] do
      seed(items, [initial_actor], 1)
      assert {:ok, 27} = ScopedBackground.dispatch(raw(items), 500, scope: scope)
    end

    old_publish(Enum.map(old, & &1.id), scope)

    for group <- Enum.chunk_every(Enum.map(candidate, & &1.id), 4),
        do: assert(Enum.all?(Stats.consume(group, scope: scope), &(&1.status == :committed)))

    for item <- old ++ candidate, do: assert_exact(item.id)
    for items <- [old, candidate], do: seed(items, actors)
    [old_warm | old_targets] = old
    [new_warm | new_targets] = candidate

    for items <- [old, candidate] do
      assert {:ok, _} = ScopedBackground.dispatch(raw(items), 500, scope: scope)
      assert {:ok, _} = ScopedBackground.dispatch(raw(items), 500, scope: scope)
    end

    old_publish([old_warm.id], scope)
    Stats.consume([new_warm.id], scope: scope)
    {old_order, old_claim} = measured(fn -> ScopedBackground.stats_targets(raw(old_targets)) end)
    {new_order, new_claim} = measured(fn -> ScopedBackground.stats_targets(raw(new_targets)) end)
    assert length(old_order) == 25 and length(new_order) == 25
    assert old_order == Enum.map(Enum.take(old_targets, 25), & &1.id)
    assert new_order == Enum.map(Enum.take(new_targets, 25), & &1.id)
    pairs = Enum.zip(Enum.chunk_every(old_order, 4), Enum.chunk_every(new_order, 4))

    measured_pairs =
      Enum.with_index(pairs)
      |> Enum.map(fn {{old_ids, new_ids}, i} ->
        old_call = fn -> measure_batch(old_ids, scope, :old) end
        new_call = fn -> measure_batch(new_ids, scope, :new) end

        {o, n} =
          if rem(i, 2) == 0,
            do: {old_call.(), new_call.()},
            else: reverse_pair(new_call.(), old_call.())

        %{index: i, targets: length(old_ids), old: o, new: n}
      end)

    for row <- measured_pairs do
      assert row.old.sql_count == 17 * row.targets
      assert row.new.sql_count < row.old.sql_count or row.targets == 1
      assert row.new.transactions == 1 and row.old.transactions == row.targets
    end

    [old_last] = ScopedBackground.stats_targets(raw(old_targets))
    [new_last] = ScopedBackground.stats_targets(raw(new_targets))
    assert old_last == List.last(old_targets).id and new_last == List.last(new_targets).id
    old_publish([old_last], scope)
    Stats.consume([new_last], scope: scope)
    for item <- old ++ candidate, do: assert_exact(item.id)
    assert Coverage.dropped() == 0

    IO.inspect(
      %{
        samples: measured_pairs,
        old_claim: old_claim,
        new_claim: new_claim,
        scope: scope,
        fairness_last: true,
        dropped: Coverage.dropped()
      },
      label: "C2 finite capacity",
      limit: :infinity,
      printable_limit: :infinity
    )
  end

  defp reverse_pair(n, o), do: {o, n}

  defp old_publish(ids, scope) do
    Enum.map(ids, fn id ->
      Coverage.transaction(:stats, [scope: scope], fn ->
        ConsumerProgress.run("stats", id, fn -> Publisher.publish(:g4, id) end)
      end)
    end)
  end

  defp measure_batch(ids, scope, version) do
    before = Coverage.rows() |> Enum.map(& &1.sequence) |> Enum.max(fn -> 0 end)

    {result, timing} =
      measured(fn ->
        if version == :old, do: old_publish(ids, scope), else: Stats.consume(ids, scope: scope)
      end)

    if version == :new, do: assert(Enum.all?(result, &(&1.status == :committed)))

    traces =
      Enum.filter(Coverage.rows(), &(&1.sequence > before and &1.role in [:stats, :stats_batch]))

    lower = Enum.sum(Enum.map(traces, &max(0, &1.prepared_us - &1.begin_returned_us)))

    upper =
      Enum.sum(Enum.map(traces, &(&1.returned_us - &1.entered_us - (&1.begin_queue_us || 0))))

    Map.merge(timing, %{hold_lower_us: lower, hold_upper_us: upper, transactions: length(traces)})
  end

  defp measured(fun) do
    ref = {__MODULE__, make_ref()}

    :telemetry.attach(
      ref,
      [:interaction_a0, :background_repo, :query],
      fn _, m, d, _ ->
        rows =
          case d.result do
            {:ok, %{num_rows: n}} -> n
            _ -> nil
          end

        Process.put(ref, [
          %{
            sql: d.query,
            rows: rows,
            query_us: micros(m[:query_time]),
            queue_us: micros(m[:queue_time])
          }
          | Process.get(ref, [])
        ])
      end,
      nil
    )

    start = Coverage.now()

    try do
      result = fun.()
      elapsed = Coverage.now() - start
      rows = Enum.reverse(Process.get(ref, []))

      {result,
       %{
         wall_us: elapsed,
         sql_count: length(rows),
         query_us: Enum.sum(Enum.map(rows, &(&1.query_us || 0))),
         queue_us: Enum.sum(Enum.map(rows, &(&1.queue_us || 0))),
         sql: rows
       }}
    after
      :telemetry.detach(ref)
      Process.delete(ref)
    end
  end

  defp micros(nil), do: nil
  defp micros(x), do: System.convert_time_unit(x, :native, :microsecond)
  defp raw(items), do: Enum.map(items, &Ecto.UUID.dump!(&1.id))

  defp state(id) do
    raw = Ecto.UUID.dump!(id)

    stats =
      Repo.one(
        from(s in "a0_boundary_stats",
          where: s.article_id == ^raw,
          select: %{
            count: s.count,
            members: fragment("rb64_to_array(?)", s.user_ids),
            cardinality: fragment("rb64_cardinality(?)", s.user_ids),
            revision: s.revision
          }
        )
      )

    p =
      Repo.one(
        from(p in "a0_boundary_consumer_progress",
          where: p.article_id == ^raw and p.consumer == "stats",
          select: %{failures: p.total_failures, generation: p.generation}
        )
      )

    revision =
      Repo.one(
        from(f in "a0_boundary_publications", where: f.article_id == ^raw, select: f.revision)
      )

    %{
      stats: stats,
      pending:
        Repo.aggregate(
          from(t in "a0_boundary_todos", where: t.article_id == ^raw and not t.done),
          :count
        ),
      failures: if(p, do: p.failures, else: 0),
      generation: if(p, do: p.generation, else: nil),
      revision: revision
    }
  end

  defp assert_exact(id) do
    s = state(id)

    expected =
      Repo.all(
        from(f in ArticleUpvote,
          where: f.article_id == ^id,
          order_by: f.user_id,
          select: f.user_id
        )
      )

    assert s.pending == 0 and s.stats.members == expected and s.stats.count == length(expected) and
             s.stats.cardinality == length(expected) and s.stats.revision == s.revision

    raw = Ecto.UUID.dump!(id)

    revisions =
      Repo.all(
        from(p in "a0_boundary_publication_events",
          where: p.article_id == ^raw,
          order_by: p.revision,
          select: p.revision
        )
      )

    assert revisions == Enum.to_list(1..s.revision)
    assert s.generation >= s.revision
  end

  defp identities(ids) do
    Repo.all(
      from(r in CommandReceipt,
        join: e in "a0_boundary_events",
        on: e.operation_ref == r.operation_ref,
        where: e.article_id in ^ids,
        select:
          {r.command_id,
           %{
             source_id: e.id,
             event_id: type(e.event_id, Ecto.UUID),
             operation_ref: r.operation_ref,
             article: type(e.article_id, Ecto.UUID)
           }}
      )
    )
    |> Map.new()
  end

  defp wait(fun, deadline \\ System.monotonic_time(:millisecond) + 15_000) do
    unless fun.() do
      assert System.monotonic_time(:millisecond) < deadline, "automatic recovery timeout"
      Process.sleep(20)
      wait(fun, deadline)
    end
  end

  defp user do
    key = Ecto.UUID.generate() |> String.replace("-", "")

    {:ok, u} =
      db_insert(
        :user,
        mock_attrs(:user, %{
          login: "c2" <> String.slice(key, 0, 16),
          email: key <> "@example.test"
        })
      )

    u
  end

  defp fixture(count) do
    owner = user()
    {:ok, community} = mock_community(owner)

    articles =
      for _ <- 1..count do
        {_, article, _, _} = mock_article(:post, community, owner)
        b = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)

        %{
          id: article.id,
          path: %{community: community.slug, thread: "POST", innerId: to_string(b.inner_id)}
        }
      end

    {articles, owner}
  end

  defp seed(items, actors, count \\ 24) do
    time = DateTime.utc_now(:second)

    for article <- items do
      # Preload actual authority Fact. For capacity, 12 adds remain and six actors add then remove.
      rows =
        Enum.map(
          actors,
          &%{
            article_id: article.id,
            user_id: &1.id,
            thread: :post,
            inserted_at: time,
            updated_at: time
          }
        )

      {_, facts} = Repo.insert_all(ArticleUpvote, rows, returning: [:id, :user_id])
      removed = Enum.drop(actors, if(count == 501, do: 1, else: 12)) |> Enum.map(& &1.id)

      Repo.delete_all(
        from(f in ArticleUpvote, where: f.article_id == ^article.id and f.user_id in ^removed)
      )

      by_actor = Map.new(facts, &{&1.user_id, &1.id})

      actions =
        if count == 501 do
          [{hd(actors).id, "add"}, {hd(actors).id, "remove"}]
        else
          Enum.map(actors, &{&1.id, "add"}) ++ Enum.map(removed, &{&1, "remove"})
        end

      events =
        for i <- 0..(count - 1) do
          {actor, action} = Enum.at(actions, rem(i, length(actions)))

          %{
            event_id: Ecto.UUID.bingenerate(),
            operation_ref: Ecto.UUID.bingenerate(),
            article_id: Ecto.UUID.dump!(article.id),
            actor_id: actor,
            fact_id: by_actor[actor],
            action: action,
            occurred_at: time,
            experiment_group: "g4",
            dispatched: false
          }
        end

      Repo.insert_all("a0_boundary_events", events)
    end
  end

  defp issue(article, actor, active, scope, index) do
    name = if(active, do: "UndoUpvotePost", else: "UpvotePost")
    field = if(active, do: "undoUpvotePost", else: "upvotePost")
    command = Ecto.UUID.generate()
    query = File.read!(Path.join(System.fetch_env!("SCENARIO_GRAPHQL_DIR"), name <> ".graphql"))

    result =
      Coverage.request(scope, command, 0, index, fn ->
        body =
          simu_conn(:user, actor)
          |> put_private(:a0_group, :g4)
          |> put_private(:d12_variant, :fact_fused)
          |> post("/graphql", %{
            query: query,
            operationName: name,
            variables: %{article: article.path, commandId: command}
          })
          |> InteractionA0.TestResponse.consume()
          |> json_response(200)

        value = get_in(body, ["data", field])

        %{
          ok:
            body["errors"] in [nil, []] and value["reactionOutcome"] == "CHANGED" and
              value["commandId"] == command
        }
      end)

    assert result.ok
  end
end
