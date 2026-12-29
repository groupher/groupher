for file <- [
      "boundary.exs",
      "runtime.exs",
      "core-architecture/paths.exs",
      "test-response.exs",
      "p4-2-revision/scoped-background.exs",
      "p4-2-publication/coverage.exs",
      "p4-2-publication/publisher.exs",
      "p4-2-publication/scoped-background.exs"
    ] do
  Code.require_file("../../../../../../scripts/experiments/interaction-a0/" <> file, __DIR__)
end

defmodule InteractionA0.P42PublicationTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  import Phoenix.ConnTest
  import Plug.Conn
  import GroupherServer.Support.Factory
  import GroupherServer.Test.ConnSimulator
  alias GroupherServer.Repo
  alias GroupherServer.CMS.Model.{ArticleBinding, ArticleUpvote, CommandReceipt}
  alias InteractionA0.BackgroundRepo, as: Bg
  alias InteractionA0.P42Publication.{Coverage, ScopedBackground, BackgroundScanner, Publisher}
  alias InteractionA0.P42R.ScopedBackground, as: Original
  alias InteractionA0.ConsumerProgress
  @endpoint InteractionA0.Diagnostics.Endpoint
  @moduletag :performance
  @moduletag skip:
               System.get_env("TEST_REF_ISOLATED") != "1" or
                 System.get_env("A0_PUBLICATION_FOCUSED") != "1"
  @moduletag timeout: 60_000

  setup_all do
    assert Application.fetch_env!(:groupher_server, :managed_database_target)[:database] ==
             "groupher_groupher_d6af7f10_d6af7f107ce11860_test"

    {:ok, runtime} = InteractionA0.Runtime.prepare()
    on_exit(fn -> InteractionA0.Runtime.restore(runtime) end)
    :ok
  end

  test "C1 real SQL, rollback, generation and automatic exact coverage" do
    scope = "focused_" <> Integer.to_string(System.unique_integer([:positive]))
    :ok = Coverage.start(1000)
    on_exit(fn -> Coverage.stop() end)
    {old, actor} = fixture(3)
    {fresh, other} = fixture(3)

    for {articles, user, input_scope} <- [{old, actor, scope <> "_old"}, {fresh, other, scope}] do
      for {article, index} <- Enum.with_index(articles),
          do: issue(article, user, false, input_scope, index * 100)

      issue(hd(articles), user, true, input_scope, 300)
    end

    old_ids = ids(old)
    fresh_ids = ids(fresh)
    {old_result, old_sql} = sql(fn -> Original.dispatch(old_ids) end)
    assert old_result == {:ok, 4}
    assert length(upserts(old_sql)) == 3

    {error, _} =
      sql(fn ->
        ScopedBackground.dispatch(fresh_ids, 500,
          scope: scope,
          before_commit: fn -> Bg.rollback(:forced) end
        )
      end)

    assert error == {:error, :forced}
    assert previews(fresh_ids) == []
    assert todos(fresh_ids) == []
    {candidate, new_sql} = sql(fn -> ScopedBackground.dispatch(fresh_ids, 500, scope: scope) end)
    assert candidate == {:ok, 4}
    assert length(upserts(new_sql)) == 1
    assert hd(upserts(new_sql)).rows == 3

    assert Enum.map(previews(old_ids), &Map.take(&1, [:requested, :applied, :revision, :members])) ==
             Enum.map(
               previews(fresh_ids),
               &Map.take(&1, [:requested, :applied, :revision, :members])
             )

    assert length(todos(fresh_ids)) == 4
    {empty, empty_sql} = sql(fn -> ScopedBackground.dispatch(fresh_ids, 500, scope: scope) end)
    assert empty == {:ok, 0}
    assert upserts(empty_sql) == []
    first = hd(fresh)
    before = Enum.find(previews(fresh_ids), &(&1.article == Ecto.UUID.dump!(first.id)))
    issue(first, other, false, scope, 400)
    {single, single_sql} = sql(fn -> ScopedBackground.dispatch(fresh_ids, 500, scope: scope) end)
    assert single == {:ok, 1} and length(upserts(single_sql)) == 1
    pending = Enum.find(previews(fresh_ids), &(&1.article == before.article))
    assert pending.requested == before.requested + 1 and pending.oldest == before.oldest

    assert {:ok, _} =
             Coverage.transaction(:preview, [scope: scope], fn ->
               ConsumerProgress.run("preview", first.id, fn -> Publisher.preview(first.id) end)
             end)

    settled = Enum.find(previews(fresh_ids), &(&1.article == before.article))
    assert settled.applied == settled.requested
    issue(first, other, true, scope, 500)
    assert {:ok, 1} = ScopedBackground.dispatch(fresh_ids, 500, scope: scope)
    dirty = Enum.find(previews(fresh_ids), &(&1.article == before.article))

    assert DateTime.compare(dirty.oldest, pending.oldest) == :gt and
             dirty.applied == settled.applied and
             dirty.revision == settled.revision

    assert dirty.members == settled.members
    # Hold a real Preview transaction while a new dispatch waits for the same row.
    parent = self()

    publishing =
      Task.async(fn ->
        Coverage.transaction(:preview, [scope: scope], fn ->
          ConsumerProgress.run("preview", first.id, fn ->
            Publisher.preview(first.id,
              before_commit: fn ->
                send(parent, :preview_locked)

                receive do
                  :release -> :ok
                after
                  3000 -> raise "release timeout"
                end
              end
            )
          end)
        end)
      end)

    assert_receive :preview_locked, 3000
    issue(first, other, false, scope, 600)
    issue(first, other, true, scope, 700)
    concurrent = Task.async(fn -> ScopedBackground.dispatch(fresh_ids, 500, scope: scope) end)
    assert Task.yield(concurrent, 50) == nil
    send(publishing.pid, :release)
    assert {:ok, _} = Task.await(publishing, 5000)
    assert {:ok, 2} = Task.await(concurrent, 5000)
    merged = Enum.find(previews(fresh_ids), &(&1.article == before.article))
    assert merged.requested == merged.applied + 1 and merged.members == []
    assert DateTime.compare(merged.oldest, dirty.oldest) in [:gt, :eq]

    assert {:error, {:consumer_failure, _}} =
             Coverage.transaction(:preview, [scope: scope], fn ->
               ConsumerProgress.run("preview", first.id, fn ->
                 Publisher.preview(first.id, before_commit: fn -> Bg.rollback(:forced) end)
               end)
             end)

    assert Enum.find(previews(fresh_ids), &(&1.article == before.article)) == merged

    assert {:error, {:consumer_failure, _}} =
             Coverage.transaction(:stats, [scope: scope], fn ->
               ConsumerProgress.run("stats", first.id, fn ->
                 Publisher.publish(:g4, first.id, 500,
                   before_commit: fn -> Bg.rollback(:forced) end
                 )
               end)
             end)

    assert Enum.all?(todos(fresh_ids), &(not &1))
    # Last input has already committed; scheduler alone must finish Stats and Preview.
    [dispatch, stats, preview] = ScopedBackground.queues(scope)

    start_supervised!(
      {Oban,
       name: :a0_boundary_oban,
       repo: Bg,
       prefix: InteractionA0.Runtime.jobs_prefix(),
       queues: [{dispatch, 1}, {stats, 2}, {preview, 1}],
       plugins: [],
       testing: :disabled}
    )

    scanner =
      start_supervised!({BackgroundScanner, articles: Enum.map(fresh, & &1.id), scope: scope})

    wait(fn ->
      Enum.all?(todos(fresh_ids), & &1) and
        Enum.all?(previews(fresh_ids), &(&1.applied == &1.requested))
    end)

    # Wait for post-commit callback arrival too; DB visibility can precede the collector callback.
    mapping =
      Repo.all(
        from(r in CommandReceipt,
          join: e in "a0_boundary_events",
          on: e.operation_ref == r.operation_ref,
          where: e.article_id in ^fresh_ids,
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

    IO.inspect(Enum.frequencies_by(Coverage.rows(), & &1.role),
      label: "coverage rows before callback wait"
    )

    wait(fn ->
      joined = Coverage.correlate(Coverage.rows(), mapping) |> Enum.filter(& &1.event)
      length(joined) == 8 and Enum.all?(joined, &(&1.stats && &1.preview && &1.dispatch))
    end)

    records = Coverage.rows()
    joined = Coverage.correlate(Enum.reverse(records), mapping) |> Enum.filter(& &1.event)
    assert length(joined) == 8

    for row <- joined do
      assert row.duplicates == %{dispatch: 0, stats: 0, preview: 0, request: 0}
      assert row.stats_bounds_us.upper >= row.stats_bounds_us.lower
      assert row.preview_bounds_us.upper >= row.preview_bounds_us.lower
      assert row.preview.payload.generation >= row.generation
    end

    assert Enum.count(records, &(&1.role == :attempt and &1.outcome == :failed)) == 3

    assert Enum.any?(
             joined,
             &(&1.preview.payload.changed == false and &1.generation == merged.requested)
           )

    assert Enum.all?(joined, &(&1.outcome == :covered and &1.anomaly == false))
    assert Coverage.dropped() == 0
    assert Enum.all?(todos(fresh_ids), & &1)
    assert Enum.all?(previews(fresh_ids), &(&1.applied == &1.requested))
    stop_supervised!(BackgroundScanner)
    assert not Process.alive?(scanner)

    old_cost =
      for article <- old do
        {stats_result, stats_sql} =
          sql(fn ->
            ConsumerProgress.run("stats", article.id, fn ->
              InteractionA0.Background.publish(:g4, article.id)
            end)
          end)

        {preview_result, preview_sql} =
          sql(fn ->
            ConsumerProgress.run("preview", article.id, fn ->
              InteractionA0.Background.preview(article.id)
            end)
          end)

        assert match?({:ok, _}, stats_result) and match?({:ok, _}, preview_result)
        {length(stats_sql), length(preview_sql)}
      end

    assert Enum.all?(old_cost, &(&1 == {17, 9}))
    assert Enum.all?(todos(old_ids), & &1)
    assert Enum.all?(previews(old_ids), &(&1.applied == &1.requested))

    final = fn articles ->
      Enum.map(articles, fn article ->
        raw = Ecto.UUID.dump!(article.id)
        p = Enum.find(previews([raw]), &(&1.article == raw))

        stats =
          Repo.one(
            from(s in "a0_boundary_stats",
              where: s.article_id == ^raw,
              select: %{
                count: s.count,
                cardinality: fragment("rb64_cardinality(?)", s.user_ids),
                members: fragment("rb64_to_array(?)", s.user_ids)
              }
            )
          )

        expected =
          Repo.all(
            from(v in ArticleUpvote,
              where: v.article_id == ^article.id,
              order_by: v.user_id,
              select: v.user_id
            )
          )

        assert stats.members == expected and stats.cardinality == length(expected) and
                 stats.count == length(expected)

        key =
          struct!(GroupherServer.CMS.Interactions.Model.MemberPreviewBatch,
            article_id: article.id,
            type: :upvote
          )

        {:ok, users} = GroupherServer.CMS.Interactions.MemberPreviews.Projection.members(key)
        assert Enum.map(p.members, & &1["user_id"]) == Enum.map(users, & &1.user_id)
        {stats.count, length(p.members)}
      end)
    end

    assert final.(fresh) == final.(old) and final.(fresh) == [{0, 0}, {1, 1}, {1, 1}]
    assert Enum.all?(Enum.filter(records, &(&1.role == :stats)), &(&1.sql_count == 17))
    assert Enum.all?(Enum.filter(records, &(&1.role == :preview)), &(&1.sql_count == 9))
    # Sanitized representative SQL; no parameters or identities in output.
    IO.inspect(
      %{
        old_sql_count: length(old_sql),
        candidate_sql_count: length(new_sql),
        old_queue_us: Enum.sum(Enum.map(old_sql, &(&1.queue_us || 0))),
        candidate_queue_us: Enum.sum(Enum.map(new_sql, &(&1.queue_us || 0))),
        old: upserts(old_sql),
        candidate: upserts(new_sql),
        empty: upserts(empty_sql),
        single: upserts(single_sql),
        samples: length(joined),
        statuses: Enum.frequencies_by(joined, & &1.outcome),
        old_publisher_sql: old_cost,
        candidate_publisher_sql:
          Enum.frequencies_by(
            Enum.filter(records, &(&1.role in [:stats, :preview])),
            &{&1.role, &1.sql_count}
          ),
        callback_us: Enum.sum(Enum.map(records, &Map.get(&1, :telemetry_us, 0))),
        collector_us: Coverage.collector_us(),
        timeline:
          Enum.map(
            records,
            &Map.take(&1, [
              :scope,
              :role,
              :sequence,
              :job,
              :job_started,
              :targets_claimed,
              :entered_us,
              :claimed,
              :begin_returned_us,
              :begin_query_us,
              :begin_queue_us,
              :prepared_us,
              :commit,
              :returned_us,
              :sql_count,
              :telemetry_us,
              :outcome
            ])
          ),
        coverage:
          Enum.map(joined, fn row ->
            %{
              event: row.identity.event_id,
              operation_ref: row.identity.operation_ref,
              article: row.identity.article,
              generation: row.generation,
              stats_revision: row.stats.payload.revision,
              preview_applied: row.preview.payload.generation,
              preview_revision: row.preview.payload.revision,
              preview_changed: row.preview.payload.changed,
              stats_job: row.stats.job,
              preview_job: row.preview.job,
              request: row.request.command,
              dispatch_batch: row.dispatch.sequence,
              stats_commit: row.stats.commit,
              preview_commit: row.preview.commit,
              request_commit: row.request.commit
            }
          end),
        dropped: Coverage.dropped(),
        generations: Enum.map(joined, &{&1.generation, &1.preview.payload.generation}),
        bounds: Enum.map(joined, &{&1.stats_bounds_us, &1.preview_bounds_us})
      },
      label: "publication focused evidence",
      limit: :infinity
    )
  end

  defp wait(fun, deadline \\ System.monotonic_time(:millisecond) + 10_000) do
    unless fun.() do
      assert System.monotonic_time(:millisecond) < deadline, "automatic drain or evidence timeout"
      Process.sleep(20)
      wait(fun, deadline)
    end
  end

  defp sql(fun) do
    ref = {__MODULE__, make_ref()}

    :telemetry.attach(
      ref,
      [:interaction_a0, :background_repo, :query],
      fn _, m, data, _ ->
        rows =
          case data.result do
            {:ok, %{num_rows: n}} -> n
            _ -> nil
          end

        Process.put(ref, [
          %{
            sql: data.query,
            rows: rows,
            query_us: micros(m[:query_time]),
            queue_us: micros(m[:queue_time])
          }
          | Process.get(ref, [])
        ])
      end,
      nil
    )

    try do
      result = fun.()
      {result, Enum.reverse(Process.get(ref, []))}
    after
      :telemetry.detach(ref)
      Process.delete(ref)
    end
  end

  defp micros(nil), do: nil
  defp micros(n), do: System.convert_time_unit(n, :native, :microsecond)

  defp upserts(rows),
    do: Enum.filter(rows, &String.starts_with?(&1.sql, "INSERT INTO \"a0_boundary_previews\""))

  defp ids(articles), do: Enum.map(articles, &Ecto.UUID.dump!(&1.id))

  defp previews(ids),
    do:
      Repo.all(
        from(p in "a0_boundary_previews",
          where: p.article_id in ^ids,
          order_by: p.article_id,
          select: %{
            article: p.article_id,
            requested: p.requested,
            applied: p.applied,
            oldest: p.oldest_at,
            revision: p.revision,
            members: p.members
          }
        )
      )

  defp todos(ids),
    do: Repo.all(from(t in "a0_boundary_todos", where: t.article_id in ^ids, select: t.done))

  defp fixture(count) do
    key = Ecto.UUID.generate() |> String.replace("-", "")

    {:ok, owner} =
      db_insert(
        :user,
        mock_attrs(:user, %{
          login: "pub" <> String.slice(key, 0, 16),
          email: key <> "@example.test"
        })
      )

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

    {articles, owner}
  end

  defp issue(article, actor, active, scope, index) do
    name = if active, do: "UndoUpvotePost", else: "UpvotePost"
    field = if active, do: "undoUpvotePost", else: "upvotePost"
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
