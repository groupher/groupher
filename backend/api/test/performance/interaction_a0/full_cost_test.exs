Code.require_file("../../../../../scripts/experiments/interaction-a0/boundary.exs", __DIR__)
Code.require_file("../../../../../scripts/experiments/interaction-a0/prior-state.exs", __DIR__)
Code.require_file("../../../../../scripts/experiments/interaction-a0/cost.exs", __DIR__)
Code.require_file("../../../../../scripts/experiments/interaction-a0/runtime.exs", __DIR__)

defmodule InteractionA0.FullCostTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  import Phoenix.ConnTest
  import Plug.Conn
  import GroupherServer.Support.Factory
  import GroupherServer.Test.ConnSimulator
  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.{ArticleBinding, ArticleUpvote, CommandReceipt}
  alias CMS.Outbox.Event
  alias InteractionA0.BackgroundRepo
  @endpoint InteractionA0.Endpoint
  @moduletag :performance
  @moduletag skip:
               System.get_env("TEST_REF_ISOLATED") != "1" or
                 System.get_env("A0_FULL_COST") != "1"
  @moduletag timeout: 900_000
  @group System.get_env("A0_GROUP", "g0-sql")
  @group_atom if(@group == "g0-sql", do: :g0, else: :g4)
  @case System.get_env("A0_COST_CASE", "hotspot")
  @count String.to_integer(System.get_env("A0_COST_REQUESTS", "1000"))
  @concurrency String.to_integer(System.get_env("A0_COST_CONCURRENCY", "4"))

  setup_all do
    target = Application.fetch_env!(:groupher_server, :managed_database_target)
    expected = if @group == "g0-sql", do: "interaction-a0-g0-cost", else: "interaction-async-a0"
    assert @group in ["g0-sql", "g4"]
    assert @case in ["hotspot", "distributed", "mixed", "sparse"]
    assert String.contains?(File.cwd!(), "/#{expected}/groupher/backend/api")
    assert String.ends_with?(target[:database], "_test")

    {:ok, runtime} = InteractionA0.Runtime.prepare()
    on_exit(fn -> InteractionA0.Runtime.restore(runtime) end)

    :ok
  end

  test "real foreground plus actual consumers and terminal acknowledgements" do
    {:ok, owner} = user()
    {:ok, community} = mock_community(owner)
    n = if @case == "sparse", do: 1, else: @count

    target_count =
      case @case do
        "distributed" -> n
        "mixed" -> 1 + max(1, div(n, 10))
        _ -> 1
      end

    articles =
      for target_index <- 1..target_count do
        {_, article, _, _} = mock_article(:post, community, owner)

        template =
          if @case == "hotspot" or (@case == "mixed" and target_index == 1) do
            {:ok, initializer} = user()
            {:ok, value} = InteractionA0.PriorState.template(article, initializer)
            value
          else
            nil
          end

        binding = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)

        {article, template,
         %{community: community.slug, thread: "POST", innerId: to_string(binding.inner_id)}}
      end

    fixtures =
      for i <- 0..(n - 1) do
        index =
          case @case do
            "distributed" -> i
            "mixed" -> if(i < n - target_count + 1, do: 0, else: i - n + target_count)
            _ -> 0
          end

        {article, template, path} = Enum.at(articles, index)
        {:ok, actor} = user()

        if template do
          assert {:ok, 1} = InteractionA0.PriorState.seed_member(article, actor, template)
        end

        %{article_id: article.id, actor: actor, path: path, command: Ecto.UUID.generate()}
      end

    ids = Enum.map(articles, fn {article, _, _} -> article.id end)
    start_consumers()

    if @group_atom == :g0 do
      conf = Oban.config()

      File.write!(
        System.fetch_env!("A0_FULL_COST_REPORT") <> ".runtime.json",
        Jason.encode!(%{
          database: Repo.config()[:database],
          actual_pool: inspect(Ecto.Adapter.lookup_meta(Repo).opts[:pool]),
          bg_database: BackgroundRepo.config()[:database],
          oban:
            Map.take(conf, [:testing, :prefix])
            |> Map.merge(%{
              peer: inspect(conf.peer),
              stager: inspect(conf.stager),
              engine: inspect(conf.engine)
            })
        }) <> "\n"
      )
    end

    assert :ok = await_background(ids)
    job_floor = job_floor()
    doc = File.read!(Path.join(System.fetch_env!("SCENARIO_GRAPHQL_DIR"), "UpvotePost.graphql"))
    cost = InteractionA0.Cost.start()
    assert cost != nil
    assert is_integer(cost.before.storage.database_bytes)
    assert map_size(cost.before.cpu_us) > 0
    on_exit(fn -> InteractionA0.Cost.cancel(cost) end)
    started = System.monotonic_time(:microsecond)

    attempts =
      fixtures
      |> Task.async_stream(
        fn fixture ->
          before = System.monotonic_time(:microsecond)

          response =
            simu_conn(:user, fixture.actor)
            |> put_private(:a0_group, @group_atom)
            |> put_req_header("x-request-id", Ecto.UUID.generate())
            |> post("/graphql", %{
              query: doc,
              operationName: "UpvotePost",
              variables: %{article: fixture.path, commandId: fixture.command}
            })
            |> json_response(200)

          assert response["errors"] in [nil, []], inspect(response)
          result = response["data"]["upvotePost"]
          assert result["commandId"] == fixture.command
          assert result["reactionOutcome"] == "CHANGED"
          assert result["interactionState"]["viewerHasUpvoted"] == true
          %{elapsed_us: System.monotonic_time(:microsecond) - before, command_id: fixture.command}
        end,
        max_concurrency: @concurrency,
        timeout: 120_000,
        ordered: false
      )
      |> Enum.map(fn {:ok, attempt} -> attempt end)

    frontend_us = System.monotonic_time(:microsecond) - started

    File.write!(
      System.fetch_env!("A0_FULL_COST_REPORT") <> ".frontend.json",
      Jason.encode!(%{
        group: @group,
        case: @case,
        attempts: attempts,
        frontend_us: frontend_us,
        background_drain_status: "not yet verified"
      }) <> "\n"
    )

    InteractionA0.Cost.phase(cost, :post_input_background_drain)
    drain_started = System.monotonic_time(:microsecond)
    drain_result = await_background(ids)
    drain_us = System.monotonic_time(:microsecond) - drain_started
    aggregate = InteractionA0.Cost.finish(cost)

    expected = Enum.frequencies_by(fixtures, & &1.article_id)
    assert Repo.aggregate(from(f in ArticleUpvote, where: f.article_id in ^ids), :count) == n
    commands = Enum.map(fixtures, & &1.command)

    assert Repo.aggregate(from(r in CommandReceipt, where: r.command_id in ^commands), :count) ==
             n

    refs =
      Repo.all(
        from(r in CommandReceipt, where: r.command_id in ^commands, select: r.operation_ref)
      )

    background_observation = background_observation(ids, refs)

    # 超限也先持久化前台、实际已发生成本和可靠状态，不能用缺失摘要掩盖失败。
    report = %{
      group: @group,
      case: @case,
      valid_changes: n,
      target_count: target_count,
      fixture_profile:
        "hot target uses prior state; cold targets have no artificial warm votes or participation mapping",
      concurrency: @concurrency,
      frontend_us: frontend_us,
      background_drain_us: drain_us,
      background_drain_status:
        if(drain_result == :ok, do: "drained", else: "observation_timeout"),
      validation_status: "foreground_reconciled_background_observed",
      aggregate_cost: aggregate,
      attempts: attempts,
      background_observation: background_observation,
      background:
        if(@group_atom == :g0,
          do: "actual default Oban plus original Dispatcher, interaction and preview workers",
          else: "actual experimental Dispatcher Stats Preview"
        ),
      limitations: [
        "Search platform and queue use test fakes, no remote provider cost",
        "no linked Ticket fixture",
        "test environment suppresses optional enqueue paths",
        "finite total-work test, not sustainable throughput",
        "G4 includes only Stats and Preview; retained publication intents have no downstream delivery in this prototype",
        "timeout cost is an incomplete-work observation, never completed total cost"
      ]
    }

    write_report(report)

    if drain_result != :ok do
      stop_consumers()

      flunk(
        "background did not acknowledge within 120 seconds; partial cost and owned backlog persisted"
      )
    end

    if @group_atom == :g0 do
      events =
        Repo.all(
          from(e in Event,
            where: e.operation_ref in ^refs and e.event == "interaction.post_upvote_added",
            select: e.status
          )
        )

      assert length(events) == n
      assert Enum.all?(events, &(&1 == :done))
    end

    for {id, count} <- expected do
      if @group_atom == :g4 do
        assert %{count: ^count, card: ^count} =
                 BackgroundRepo.one(
                   from(s in "a0_boundary_stats",
                     where: s.article_id == type(^id, Ecto.UUID),
                     select: %{count: s.count, card: fragment("rb64_cardinality(?)", s.user_ids)}
                   )
                 )
      else
        assert %{count: ^count, card: ^count} =
                 Repo.one(
                   from(s in CMS.Model.PostReactionInfo,
                     where: s.article_id == ^id,
                     select: %{
                       count: s.upvotes_count,
                       card: fragment("rb64_cardinality(?)", s.upvoted_user_ids)
                     }
                   )
                 )
      end
    end

    stop_consumers()
    cleanup = retention_cost(commands, refs, ids, job_floor)

    write_report(
      report
      |> Map.put(:cleanup_cost, cleanup)
      |> Map.put(:validation_status, "complete_with_retention_scope")
    )

    assert {:ok, :ok} = CMS.Seeds.FullCommunity.delete(community.slug)
  end

  defp start_consumers do
    if @group_atom == :g0 do
      # Only the fresh cost checkout may start the unscoped production Dispatcher.
      assert Repo.aggregate(from(e in Event, where: e.status == :running), :count) == 0

      start_supervised!(
        {Oban,
         repo: Repo, queues: [cms_outbox: 5, member_preview: 3], plugins: [], testing: :disabled}
      )

      start_supervised!(CMS.Outbox.Dispatcher)
    else
      start_supervised!(
        {Oban,
         name: :a0_boundary_oban,
         repo: BackgroundRepo,
         prefix: InteractionA0.Runtime.jobs_prefix(),
         queues: [a0_boundary_dispatch: 1, a0_boundary_stats: 2, a0_boundary_preview: 1],
         plugins: [],
         testing: :disabled}
      )

      start_supervised!({InteractionA0.BackgroundScanner, group: :g4, poll_ms: 50})
    end
  end

  defp stop_consumers do
    if @group_atom == :g0 do
      stop_supervised!(CMS.Outbox.Dispatcher)
      stop_supervised!(Oban)
    else
      stop_supervised!(InteractionA0.BackgroundScanner)
      stop_supervised!(:a0_boundary_oban)
    end
  end

  defp await_background(ids, deadline \\ System.monotonic_time(:millisecond) + 120_000) do
    pending =
      InteractionA0.Cost.probe(fn ->
        if @group_atom == :g0 do
          events =
            Repo.exists?(
              from(e in Event,
                where:
                  e.resource_id in ^ids and e.status != :done and
                    e.event in [
                      "interaction.post_upvote_added",
                      "interaction.post_upvote_removed"
                    ]
              )
            )

          previews =
            Repo.exists?(
              from(p in CMS.Interactions.Model.MemberPreviewBatch, where: p.article_id in ^ids)
            )

          jobs =
            Repo.exists?(
              from(j in Oban.Job,
                where:
                  j.queue in ["cms_outbox", "member_preview"] and
                    j.state in ["available", "scheduled", "executing", "retryable"]
              )
            )

          events or previews or jobs
        else
          binary_ids = Enum.map(ids, &Ecto.UUID.dump!/1)

          BackgroundRepo.exists?(
            from(e in "a0_boundary_events",
              where: e.article_id in ^binary_ids and e.dispatched == false
            )
          ) or
            BackgroundRepo.exists?(
              from(t in "a0_boundary_todos",
                where: t.article_id in ^binary_ids and t.done == false
              )
            ) or
            BackgroundRepo.exists?(
              from(p in "a0_boundary_previews",
                where: p.article_id in ^binary_ids and p.requested > p.applied
              )
            ) or
            BackgroundRepo.exists?(
              from(j in Oban.Job,
                where:
                  j.queue in ["a0_boundary_dispatch", "a0_boundary_stats", "a0_boundary_preview"] and
                    j.state in ["available", "scheduled", "executing", "retryable"]
              ),
              prefix: InteractionA0.Runtime.jobs_prefix()
            )
        end
      end)

    if pending do
      if System.monotonic_time(:millisecond) >= deadline do
        {:error, :observation_timeout}
      else
        Process.sleep(20)
        await_background(ids, deadline)
      end
    else
      :ok
    end
  end

  defp write_report(report) do
    File.write!(System.fetch_env!("A0_FULL_COST_REPORT"), Jason.encode!(report) <> "\n")
  end

  defp job_repo, do: if(@group_atom == :g0, do: Repo, else: BackgroundRepo)

  defp job_prefix,
    do: if(@group_atom == :g0, do: "public", else: InteractionA0.Runtime.jobs_prefix())

  defp job_floor do
    job_repo().one(from(j in Oban.Job, prefix: ^job_prefix(), select: max(j.id))) || 0
  end

  defp background_observation(ids, refs) do
    if @group_atom == :g0 do
      events =
        Repo.all(
          from(e in Event,
            where: e.operation_ref in ^refs,
            select: %{
              id: e.id,
              status: e.status,
              attempts: e.attempts,
              last_error_code: e.last_error_code,
              completed_at: e.completed_at
            }
          )
        )

      %{
        events: events,
        preview_pending:
          Repo.aggregate(
            from(p in CMS.Interactions.Model.MemberPreviewBatch,
              where: p.article_id in ^ids
            ),
            :count
          ),
        jobs:
          Repo.all(
            from(j in Oban.Job,
              where: j.queue in ["cms_outbox", "member_preview"],
              group_by: j.state,
              select: %{state: j.state, count: count(j.id), max_attempt: max(j.attempt)}
            )
          )
      }
    else
      binary_ids = Enum.map(ids, &Ecto.UUID.dump!/1)

      %{
        consumer_progress: InteractionA0.ConsumerProgress.metrics(ids),
        source_events:
          BackgroundRepo.aggregate(
            from(e in "a0_boundary_events", where: e.article_id in ^binary_ids),
            :count
          ),
        source_pending:
          BackgroundRepo.aggregate(
            from(e in "a0_boundary_events",
              where: e.article_id in ^binary_ids and e.dispatched == false
            ),
            :count
          ),
        todos:
          BackgroundRepo.aggregate(
            from(t in "a0_boundary_todos", where: t.article_id in ^binary_ids),
            :count
          ),
        todos_pending:
          BackgroundRepo.aggregate(
            from(t in "a0_boundary_todos",
              where: t.article_id in ^binary_ids and t.done == false
            ),
            :count
          ),
        preview_pending:
          BackgroundRepo.aggregate(
            from(p in "a0_boundary_previews",
              where: p.article_id in ^binary_ids and p.requested > p.applied
            ),
            :count
          )
      }
    end
  end

  defp retention_cost(commands, refs, ids, job_floor) do
    # 空库单轮只推进本轮 Receipt 的过期时间，时间夹具准备不计入成本。
    # 不删除失败/未决来源。正式保留期与删除后重投仍由 A0.3/A3 定稿。
    past = DateTime.add(DateTime.utc_now(), -1, :day)
    future = DateTime.add(DateTime.utc_now(), 1, :day)

    {n, _} =
      Repo.update_all(from(r in CommandReceipt, where: r.command_id in ^commands),
        set: [expires_at: past, identity_expires_at: future]
      )

    assert n == length(commands)
    compact_session = InteractionA0.Cost.start()
    on_exit(fn -> InteractionA0.Cost.cancel(compact_session) end)
    InteractionA0.Cost.phase(compact_session, :receipt_compaction)
    assert CMS.command_receipt_prune_expired(max(n, 1)) == n
    compact = InteractionA0.Cost.finish(compact_session)

    assert Repo.aggregate(
             from(r in CommandReceipt,
               where: r.command_id in ^commands and not is_nil(r.confirmation)
             ),
             :count
           ) == 0

    Repo.update_all(from(r in CommandReceipt, where: r.command_id in ^commands),
      set: [identity_expires_at: past]
    )

    session = InteractionA0.Cost.start()
    on_exit(fn -> InteractionA0.Cost.cancel(session) end)
    InteractionA0.Cost.phase(session, :eligible_retention_delete)
    assert CMS.command_receipt_prune_expired(max(n, 1)) == n
    {sources, todos} = prune_sources(refs, ids)
    jobs = prune_jobs(job_floor)
    deletion = InteractionA0.Cost.finish(session)

    assert Repo.aggregate(from(r in CommandReceipt, where: r.command_id in ^commands), :count) ==
             0

    %{
      receipt_compaction: compact,
      eligible_retention_delete: deletion,
      deleted: %{receipts: n, sources: sources, todos: todos, jobs: jobs},
      scope:
        "actual Receipt compaction/prune; bounded experimental GC of acknowledged source/todos and completed Oban jobs; simulated retention cutoff, not fixture teardown",
      retained:
        "Stats and Preview publication intents, consumer progress, version fences, Fact and public models remain; no downstream publication acknowledgement is invented",
      excluded:
        "expiration-clock fixture preparation and final community fixture teardown; full production retention policy and account cleanup are not implemented by this test"
    }
  end

  defp prune_sources(refs, ids) do
    if @group_atom == :g0 do
      query =
        from(e in Event,
          where: e.operation_ref in ^refs and e.status == :done,
          order_by: e.id,
          limit: 500,
          select: e.id
        )

      {prune_native(query, 0), 0}
    else
      binary_ids = Enum.map(ids, &Ecto.UUID.dump!/1)

      query =
        from(e in "a0_boundary_events",
          where: e.article_id in ^binary_ids and e.dispatched == true,
          order_by: e.id,
          limit: 500,
          select: e.id
        )

      prune_candidate(query, 0, 0)
    end
  end

  defp prune_native(query, total) do
    ids = Repo.all(query)

    if ids == [] do
      total
    else
      {n, _} = Repo.delete_all(from(e in Event, where: e.id in ^ids and e.status == :done))
      assert n == length(ids)
      prune_native(query, total + n)
    end
  end

  defp prune_candidate(query, sources, todos) do
    ids = BackgroundRepo.all(query)

    if ids == [] do
      {sources, todos}
    else
      assert {:ok, {count, removed}} =
               BackgroundRepo.transaction(fn ->
                 {removed, _} =
                   BackgroundRepo.delete_all(
                     from(t in "a0_boundary_todos", where: t.event_id in ^ids and t.done == true)
                   )

                 {count, _} =
                   BackgroundRepo.delete_all(
                     from(e in "a0_boundary_events", where: e.id in ^ids and e.dispatched == true)
                   )

                 {count, removed}
               end)

      assert count == length(ids) and removed == count
      prune_candidate(query, sources + count, todos + removed)
    end
  end

  defp prune_jobs(floor, total \\ 0) do
    repo = job_repo()

    ids =
      repo.all(
        from(j in Oban.Job,
          prefix: ^job_prefix(),
          where: j.id > ^floor and j.state == "completed",
          order_by: j.id,
          limit: 500,
          select: j.id
        )
      )

    if ids == [] do
      total
    else
      {n, _} =
        repo.delete_all(
          from(j in Oban.Job,
            prefix: ^job_prefix(),
            where: j.id in ^ids and j.state == "completed"
          )
        )

      assert n == length(ids)
      prune_jobs(floor, total + n)
    end
  end

  defp user do
    key = Ecto.UUID.generate() |> String.replace("-", "")

    db_insert(
      :user,
      mock_attrs(:user, %{login: "c" <> String.slice(key, 0, 17), email: key <> "@example.test"})
    )
  end
end
