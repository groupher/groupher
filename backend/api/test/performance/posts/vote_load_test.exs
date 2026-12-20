Code.require_file("../support/sql_case.exs", __DIR__)

defmodule GroupherServer.Performance.PostVoteLoadTest do
  @moduledoc false
  use ExUnit.Case, async: false
  import Ecto.Query
  import Phoenix.ConnTest
  import Plug.Conn
  import GroupherServer.Support.Factory
  import GroupherServer.Test.ConnSimulator

  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.{ArticleBinding, ArticleUpvote, CommandReceipt, PostReactionInfo}
  alias GroupherServer.Analysis.Model.ArticleParticipant
  alias GroupherServer.Observer.Logs.Model.Event
  alias GroupherServer.Performance.{SqlCapture, SqlCase}

  @endpoint GroupherServerWeb.Endpoint
  @moduletag :performance
  @moduletag skip: System.get_env("TEST_REF_ISOLATED") != "1"
  @test_timeout_ms String.to_integer(System.get_env("INTERACTION_LOAD_TEST_TIMEOUT_MS", "180000"))
  @moduletag timeout: @test_timeout_ms

  @concurrency String.to_integer(System.get_env("INTERACTION_LOAD_CONCURRENCY", "4"))
  @requests String.to_integer(System.get_env("INTERACTION_LOAD_REQUESTS", "8"))
  @window_ms String.to_integer(System.get_env("INTERACTION_LOAD_WINDOW_MS", "3000"))
  @warmup_requests String.to_integer(System.get_env("INTERACTION_LOAD_WARMUP_REQUESTS", "0"))
  @distributed_targets String.to_integer(
                         System.get_env("INTERACTION_LOAD_DISTRIBUTED_TARGETS", "64")
                       )
  @request_timeout_ms String.to_integer(
                        System.get_env("INTERACTION_LOAD_REQUEST_TIMEOUT_MS", "60000")
                      )

  @available_modes [:hotspot, :distributed, :withdrawal, :duplicate, :replay, :cold_contention]
  @requested_modes System.get_env("INTERACTION_LOAD_CASES", "") |> String.split(",", trim: true)
  if Enum.any?(@requested_modes, fn mode ->
       mode not in Enum.map(@available_modes, &Atom.to_string/1)
     end) do
    raise "Unknown INTERACTION_LOAD_CASES"
  end

  for mode <-
        Enum.filter(@available_modes, fn mode ->
          @requested_modes == [] or Atom.to_string(mode) in @requested_modes
        end) do
    @tag load_mode: mode
    test "#{mode} GraphQL vote window" do
      run_window(unquote(mode))
    end
  end

  @tag skip: System.get_env("INTERACTION_LOAD_FORMAL") == "1"
  test "reconciliation retains committed facts when response and command log are missing" do
    Sandbox.unboxed_run(Repo, fn ->
      fixture = hd(fixtures(:hotspot, 1))
      attempt = request(fixture)
      assert_expected(reconcile(attempt, fixture), :hotspot)

      {1, _} =
        Repo.delete_all(
          from(e in Event,
            where:
              e.http_request_id == ^attempt.request_id and e.command_id == ^fixture.command_id
          )
        )

      lost = %{attempt | data: nil, errors: [%{"extensions" => %{"code" => 6012}}]}
      evidence = reconcile(lost, fixture)
      assert evidence.actual_change == 1
      assert evidence.outcome == "CHANGED"
      assert evidence.execution_path == "unknown"
      assert evidence.event_count == 0
      refute confirmed_in_window?(evidence)
      refute successful?(evidence)

      replay = %{
        fixture
        | initial_receipt: receipt_evidence(fixture),
          initial: initial_state(fixture)
      }

      replayed = reconcile(request(replay), replay)
      assert_expected(replayed, :replay)
      assert replayed.actual_change == 0
    end)
  end

  @tag skip: System.get_env("INTERACTION_LOAD_FORMAL") == "1"
  test "unsubmitted and unconfirmed attempts retain distinct evidence" do
    Sandbox.unboxed_run(Repo, fn ->
      fixture = hd(fixtures(:hotspot, 1))
      raw = attempt_record(fixture, {:ok, nil}, nil)
      not_started = reconcile(raw, fixture)
      assert not_started.actual_change == 0
      assert not_started.receipt == nil

      unknown =
        reconcile(
          %{raw | attempt_status: "timeout", started_us: 1, request_started_us: 2},
          fixture
        )

      assert is_nil(unknown.actual_change)
      assert unknown.execution_path == "unknown"
    end)
  end

  @tag skip: System.get_env("INTERACTION_LOAD_FORMAL") == "1"
  test "a stable Post vote waits on the counter row" do
    Sandbox.unboxed_run(Repo, fn ->
      fixture = hd(fixtures(:hotspot))
      parent = self()

      task =
        Task.async(fn ->
          Sandbox.unboxed_run(Repo, fn ->
            pid =
              Repo.one!(
                from(a in "pg_stat_activity",
                  where: a.pid == fragment("pg_backend_pid()"),
                  select: a.pid
                )
              )

            send(parent, {:vote_connection, pid})
            assert_receive :vote, 5_000
            request(fixture)
          end)
        end)

      try do
        assert_receive {:vote_connection, pid}, 5_000

        assert {:ok, observed} =
                 Repo.transaction(fn ->
                   Repo.one!(
                     from(r in PostReactionInfo,
                       where: r.article_id == ^fixture.article_id,
                       select: r.id,
                       lock: "FOR NO KEY UPDATE NOWAIT"
                     )
                   )

                   locked_at = System.monotonic_time(:microsecond)
                   send(task.pid, :vote)
                   wait_us = observe_wait(pid, System.monotonic_time(:millisecond) + 2_000)

                   %{
                     wait_observed_us: wait_us,
                     holder_before_release_us: System.monotonic_time(:microsecond) - locked_at
                   }
                 end)

        attempt = task |> Task.await(10_000) |> reconcile(fixture)
        assert_expected(attempt, :hotspot)
        assert attempt.actual_change == 1
        assert attempt.status == 200 and attempt.errors == []

        report = Map.merge(observed, %{mode: :counter_lock_probe, attempt: attempt})

        File.write!(System.fetch_env!("INTERACTION_LOAD_REPORT"), Jason.encode!(report) <> "\n", [
          :append
        ])
      after
        Task.shutdown(task, :brutal_kill)
      end
    end)
  end

  defp observe_wait(pid, deadline) do
    elapsed =
      Repo.one(
        from(l in "pg_locks",
          prefix: "pg_catalog",
          where: l.pid == ^pid and not l.granted and not is_nil(l.waitstart),
          where: fragment("pg_backend_pid() = ANY(pg_blocking_pids(?))", l.pid),
          select:
            fragment("(EXTRACT(EPOCH FROM clock_timestamp() - ?) * 1000000)::bigint", l.waitstart),
          order_by: [asc: l.waitstart],
          limit: 1
        )
      )

    if is_integer(elapsed) and elapsed > 0 do
      elapsed
    else
      assert System.monotonic_time(:millisecond) < deadline,
             "Post vote did not wait on the counter row"

      Process.sleep(10)
      observe_wait(pid, deadline)
    end
  end

  defp run_window(mode) do
    supervisor = start_supervised!(Task.Supervisor)
    {warmup, fixtures} = fixture_connection(fn -> prepared_fixtures(mode) end)
    warmup(supervisor, warmup, mode)
    wall_started = DateTime.utc_now()
    started = System.monotonic_time(:microsecond)
    deadline = started + @window_ms * 1_000
    attempts = collect_attempts(supervisor, fixtures, deadline)
    drained = System.monotonic_time(:microsecond)

    # Keep raw execution evidence even if independent reconciliation fails.
    write_report(System.fetch_env!("INTERACTION_LOAD_REPORT") <> ".attempts.ndjson", %{
      mode: mode,
      window_start_utc: wall_started,
      attempts: attempts
    })

    attempts =
      fixture_connection(fn ->
        Enum.zip(fixtures, attempts)
        |> Enum.map(fn {fixture, attempt} ->
          try do
            reconcile(attempt, fixture)
          rescue
            error ->
              Map.merge(attempt, %{
                reconciliation_error: inspect(error.__struct__),
                actual_change: nil
              })
          catch
            kind, _ ->
              Map.merge(attempt, %{reconciliation_error: Atom.to_string(kind), actual_change: nil})
          end
        end)
      end)

    admitted = Enum.filter(attempts, &is_integer(&1.started_us))
    sent = Enum.filter(admitted, &is_integer(&1.request_started_us))
    completed = Enum.filter(sent, &(is_integer(&1.finished_us) and &1.finished_us < deadline))
    successful = Enum.filter(completed, &successful?/1)
    changed = Enum.filter(completed, &confirmed_in_window?/1)
    changed_total = Enum.count(admitted, &(&1.actual_change == 1))
    terminal = Enum.filter(sent, &is_integer(&1.finished_us))
    last_completion = terminal |> Enum.map(& &1.finished_us) |> Enum.max(fn -> nil end)
    drain_ms = if last_completion, do: max(1, last_completion - started) / 1_000
    started_count = length(sent)

    report = %{
      mode: mode,
      load_mode: if(sustained?(), do: "sustained", else: "finite_burst"),
      warmup_requests: length(warmup),
      distinct_article_targets: fixtures |> Enum.map(& &1.article_id) |> Enum.uniq() |> length(),
      sent_distinct_article_targets:
        sent
        |> Enum.map(&Map.get(&1, :article_id))
        |> Enum.reject(&is_nil/1)
        |> Enum.uniq()
        |> length(),
      window_ms: @window_ms,
      window_start_utc: wall_started,
      window_start_us: started,
      window_end_us: deadline,
      drain_ms: drain_ms,
      harness_drain_ms: max(1, drained - started) / 1_000,
      pool_exhausted_before_deadline: length(completed) == @requests,
      requested_count: @requests,
      not_started_count: @requests - started_count,
      not_started_after_checkout_count:
        Enum.count(admitted, &(&1.attempt_status == "not_started_after_checkout")),
      admitted_count: length(admitted),
      started_count: started_count,
      completed_count: length(completed),
      successful_count: length(successful),
      failed_count: length(completed) - length(successful),
      client_timeout_count: Enum.count(admitted, &(&1.attempt_status == "timeout")),
      in_flight: started_count - length(completed),
      completed_after_window:
        Enum.count(sent, &(is_integer(&1.finished_us) and &1.finished_us >= deadline)),
      confirmed_changed_in_window: length(changed),
      time_unknown: changed_total - length(changed),
      unresolved_count: Enum.count(admitted, &is_nil(&1.actual_change)),
      client_exit_count: Enum.count(admitted, &(&1.attempt_status == "exit")),
      outcome_matrix:
        Enum.frequencies_by(sent, fn attempt ->
          [
            Map.get(attempt, :execution_path, "unknown"),
            Map.get(attempt, :outcome) || "unknown",
            if(is_nil(attempt.actual_change), do: "unknown", else: attempt.actual_change)
          ]
          |> Enum.map_join("/", &to_string/1)
        end),
      requests_per_second: length(completed) * 1_000 / @window_ms,
      successful_requests_per_second: length(successful) * 1_000 / @window_ms,
      changes_per_second: length(changed) * 1_000 / @window_ms,
      drain_requests_per_second: if(drain_ms, do: length(terminal) * 1_000 / drain_ms),
      drain_successful_per_second:
        if(drain_ms, do: Enum.count(sent, &successful?/1) * 1_000 / drain_ms),
      concurrency: @concurrency,
      diagnostic: System.get_env("INTERACTION_LOAD_DIAGNOSTIC") == "1",
      attempts: attempts
    }

    write_report(System.fetch_env!("INTERACTION_LOAD_REPORT"), report)

    assert Enum.sum(Map.values(report.outcome_matrix)) == report.started_count

    if sustained?() do
      refute report.pool_exhausted_before_deadline,
             "fixture supply exhausted before the sustained window ended"
    end

    if @requests == 8 and @window_ms == 3_000 do
      assert started_count == @requests
      assert length(completed) == @requests
    else
      assert started_count > 0
    end

    for attempt <- attempts do
      if is_integer(attempt.request_started_us) do
        assert_expected(attempt, mode)

        if report.diagnostic do
          assert attempt.sql.status == "collected",
                 "unattributed SQL in requested diagnostic window"
        end
      else
        assert attempt.actual_change == 0

        assert Map.take(attempt.final, [:participant, :voted]) ==
                 Map.take(attempt.initial, [:participant, :voted])
      end
    end
  end

  defp write_report(path, report) do
    File.write!(path, Jason.encode!(report) <> "\n", [:append])
  end

  defp prepared_fixtures(:cold_contention) when @warmup_requests > 0 do
    {fixtures(:cold_contention, @warmup_requests), fixtures(:cold_contention, @requests)}
  end

  defp prepared_fixtures(mode) do
    fixtures(mode, @requests + @warmup_requests) |> Enum.split(@warmup_requests)
  end

  defp warmup(supervisor, fixtures, mode) do
    attempts = collect_attempts(supervisor, fixtures, :infinity)

    fixture_connection(fn ->
      attempts
      |> Enum.zip(fixtures)
      |> Enum.each(fn {attempt, fixture} ->
        assert_expected(reconcile(attempt, fixture), mode)
      end)
    end)
  end

  # Long-lived fixture preparation and independent reconciliation own no connection during the measured window.
  defp fixture_connection(run) do
    Sandbox.checkin(Repo)
    :ok = Sandbox.checkout(Repo, sandbox: false, ownership_timeout: @test_timeout_ms)

    try do
      run.()
    after
      Sandbox.checkin(Repo)
    end
  end

  defp collect_attempts(supervisor, fixtures, deadline) do
    started = :ets.new(:vote_load_attempts, [:public])

    try do
      outcomes =
        Task.Supervisor.async_stream_nolink(
          supervisor,
          fixtures,
          fn fixture ->
            admitted = System.monotonic_time(:microsecond)

            outcome =
              if deadline == :infinity or admitted < deadline do
                id = Ecto.UUID.generate()

                raw = %{
                  client_attempt_id: id,
                  command_id: fixture.command_id,
                  article_id: fixture.article_id,
                  started_us: admitted,
                  finished_us: nil,
                  request_started_us: nil,
                  request_id: nil,
                  status: nil,
                  errors: [],
                  data: nil,
                  attempt_status: "admitted"
                }

                :ets.insert(started, {fixture.command_id, raw})

                capture_attempt(fixture, id, fn ->
                  Sandbox.unboxed_run(Repo, fn ->
                    checked_out = System.monotonic_time(:microsecond)
                    conn = request_conn(fixture, id)
                    request_started = System.monotonic_time(:microsecond)

                    if deadline == :infinity or request_started < deadline do
                      :ets.insert(
                        started,
                        {fixture.command_id,
                         Map.merge(raw, %{
                           request_started_us: request_started,
                           checkout_us: checked_out - admitted,
                           connection_setup_us: request_started - checked_out
                         })}
                      )

                      request(fixture, conn, id, admitted, checked_out, request_started)
                    else
                      Map.merge(raw, %{
                        attempt_status: "not_started_after_checkout",
                        checkout_us: checked_out - admitted,
                        connection_setup_us: request_started - checked_out
                      })
                    end
                  end)
                end)
              else
                nil
              end

            {fixture.command_id, outcome}
          end,
          max_concurrency: @concurrency,
          timeout: @request_timeout_ms,
          on_timeout: :kill_task,
          zip_input_on_exit: true,
          ordered: false
        )
        |> Map.new(fn
          {:ok, {id, nil}} ->
            {id, attempt_record(%{command_id: id}, {:ok, nil}, started)}

          {:ok, {id, attempt}} ->
            {id, attempt}

          {:exit, {fixture, reason}} ->
            {fixture.command_id, attempt_record(fixture, {:exit, reason}, started)}
        end)

      Enum.map(fixtures, &Map.fetch!(outcomes, &1.command_id))
    after
      :ets.delete(started)
    end
  end

  defp attempt_record(fixture, {:ok, nil}, _started) do
    %{
      command_id: fixture.command_id,
      request_id: nil,
      started_us: nil,
      request_started_us: nil,
      finished_us: nil,
      status: nil,
      data: nil,
      errors: [],
      attempt_status: "not_started"
    }
  end

  defp attempt_record(fixture, {:exit, reason}, started) do
    raw =
      case :ets.lookup(started, fixture.command_id) do
        [{_, attempt}] -> attempt
        [] -> attempt_record(fixture, {:ok, nil}, started)
      end

    Map.merge(raw, %{
      attempt_status: if(reason == :timeout, do: "timeout", else: "exit"),
      finished_us: System.monotonic_time(:microsecond),
      failure_kind: if(is_atom(reason), do: Atom.to_string(reason), else: "task_exit")
    })
  end

  defp fixtures(mode, count \\ @requests) do
    documents = Map.new(["UpvotePost", "UndoUpvotePost"], &{&1, SqlCase.document(&1)})
    owner = unique_user()
    {:ok, community} = mock_community(owner)
    {_, article, _, _} = mock_article(:post, community, owner)

    on_exit(fn ->
      fixture_connection(fn ->
        assert {:ok, :ok} = CMS.Seeds.FullCommunity.delete(community.slug)
      end)
    end)

    # For sustained reads, distribute independent user intents across a fixed, reportable Article set.
    targets =
      if mode == :distributed and sustained?() do
        for _ <- 1..min(@distributed_targets, count) do
          {_, separate, _, _} = mock_article(:post, community, owner)
          separate
        end
      else
        []
      end

    Enum.map(1..count, fn index ->
      target =
        cond do
          targets != [] ->
            Enum.at(targets, rem(index - 1, length(targets)))

          mode == :distributed ->
            {_, separate, _, _} = mock_article(:post, community, owner)
            separate

          true ->
            article
        end

      user = unique_user()
      binding = Repo.get_by!(ArticleBinding, article_id: target.id, community_id: community.id)
      path = %{community: community.slug, thread: "POST", innerId: to_string(binding.inner_id)}
      command_id = Ecto.UUID.generate()

      fixture = %{
        article_id: target.id,
        user: user,
        documents: documents,
        path: path,
        command_id: command_id,
        operation: "UpvotePost",
        field: "upvotePost"
      }

      fixture =
        case {mode, sustained?()} do
          {stable, true} when stable in [:hotspot, :distributed] ->
            # Only fixture preparation uses domain commands. Every measured intent uses real GraphQL.
            assert {:ok, _} = CMS.Interactions.upvote(target, user, Ecto.UUID.generate())
            assert {:ok, _} = CMS.Interactions.undo_upvote(target, user, Ecto.UUID.generate())
            fixture

          {:cold_contention, _} ->
            fixture

          {:replay, _} ->
            assert %{"reactionOutcome" => "CHANGED"} =
                     dispatch(fixture, Ecto.UUID.generate()).data

            fixture

          {:duplicate, _} ->
            assert %{"reactionOutcome" => "CHANGED"} =
                     dispatch(%{fixture | command_id: Ecto.UUID.generate()}, Ecto.UUID.generate()).data

            fixture

          {:withdrawal, _} ->
            assert %{"reactionOutcome" => "CHANGED"} =
                     dispatch(%{fixture | command_id: Ecto.UUID.generate()}, Ecto.UUID.generate()).data

            %{fixture | operation: "UndoUpvotePost", field: "undoUpvotePost"}

          _ ->
            assert %{"reactionOutcome" => "CHANGED"} =
                     dispatch(%{fixture | command_id: Ecto.UUID.generate()}, Ecto.UUID.generate()).data

            assert %{"reactionOutcome" => "CHANGED"} =
                     dispatch(
                       %{
                         fixture
                         | command_id: Ecto.UUID.generate(),
                           operation: "UndoUpvotePost",
                           field: "undoUpvotePost"
                       },
                       Ecto.UUID.generate()
                     ).data

            fixture
        end

      initial = initial_state(fixture)

      if mode == :cold_contention do
        refute initial.participant
        refute initial.projection
      else
        assert initial.participant and initial.projection
      end

      Map.merge(fixture, %{initial: initial, initial_receipt: receipt_evidence(fixture)})
    end)
  end

  defp sustained?, do: System.get_env("INTERACTION_LOAD_MODE") == "sustained"

  defp unique_user do
    key = Ecto.UUID.generate() |> String.replace("-", "") |> String.slice(0, 18)

    {:ok, user} =
      db_insert(:user, mock_attrs(:user, %{login: "v" <> key, email: key <> "@example.test"}))

    user
  end

  defp request(fixture) do
    admitted = System.monotonic_time(:microsecond)
    id = Ecto.UUID.generate()
    conn = request_conn(fixture, id)

    capture_attempt(fixture, id, fn ->
      request(fixture, conn, id, admitted, admitted, System.monotonic_time(:microsecond))
    end)
  end

  defp capture_attempt(fixture, id, run) do
    if System.get_env("INTERACTION_LOAD_DIAGNOSTIC") == "1" do
      {{:ok, result}, sample} = SqlCapture.capture(id, fixture.operation, fn -> {:ok, run.()} end)

      {queries, overhead} =
        Enum.split_with(sample.queries, fn query ->
          completed = System.convert_time_unit(query.completedNative, :native, :microsecond)

          is_integer(result.request_started_us) and completed >= result.request_started_us and
            is_integer(result.finished_us) and completed <= result.finished_us
        end)

      Map.put(result, :sql, %{
        status: sample.status,
        unattributed: sample.unattributed,
        unattributed_sources: sample.unattributedSources,
        metrics: SqlCapture.counts(queries),
        phases: phase_metrics(queries),
        setup_and_release_metrics: SqlCapture.counts(overhead),
        counter:
          Enum.filter(
            queries,
            &(&1.source == "post_reaction_infos" and &1.verb in ["UPDATE", "INSERT"])
          ),
        commit: Enum.find(queries, &(&1.verb == "COMMIT"))
      })
    else
      run.()
    end
  end

  defp phase_metrics(queries) do
    {before, rest} = Enum.split_while(queries, &(&1.verb != "BEGIN"))
    {inside, rest} = Enum.split_while(rest, &(&1.verb != "COMMIT"))
    {commit, following} = Enum.split(rest, 1)

    %{
      before_transaction: SqlCapture.counts(before),
      in_transaction: SqlCapture.counts(inside ++ commit),
      after_transaction: SqlCapture.counts(following)
    }
  end

  defp request(fixture, conn, request_id, admitted, checked_out, started) do
    result = dispatch(fixture, conn)

    finished = System.monotonic_time(:microsecond)

    Map.merge(result, %{
      client_attempt_id: request_id,
      command_id: fixture.command_id,
      article_id: fixture.article_id,
      started_us: admitted,
      request_started_us: started,
      checkout_us: checked_out - admitted,
      connection_setup_us: started - checked_out,
      finished_us: finished,
      elapsed_us: finished - started,
      total_us: finished - admitted,
      attempt_status: "completed"
    })
  end

  defp request_conn(fixture, request_id) do
    simu_conn(:user, fixture.user) |> put_req_header("x-request-id", request_id)
  end

  defp dispatch(fixture, request_id) when is_binary(request_id),
    do: dispatch(fixture, request_conn(fixture, request_id))

  defp dispatch(fixture, %Plug.Conn{} = conn) do
    conn =
      post(conn, "/graphql", %{
        query: Map.fetch!(fixture.documents, fixture.operation),
        operationName: fixture.operation,
        variables: %{article: fixture.path, commandId: fixture.command_id}
      })

    response = %{
      request_id: conn.assigns[:http_request_id],
      status: conn.status,
      response_bytes: byte_size(conn.resp_body)
    }

    case Jason.decode(conn.resp_body) do
      {:ok, body} when is_map(body) ->
        data = if is_map(body["data"]), do: Map.get(body["data"], fixture.field)
        errors = body["errors"] || []

        Map.merge(response, %{
          data: if(is_map(data), do: Map.take(data, ["commandId", "reactionOutcome"])),
          errors:
            if(is_list(errors),
              do: errors,
              else: [%{"transport_error" => "invalid_graphql_errors"}]
            )
        })

      _ ->
        Map.merge(response, %{
          data: nil,
          errors: [%{"transport_error" => "invalid_graphql_response"}]
        })
    end
  end

  defp receipt_evidence(fixture) do
    case Repo.get_by(CommandReceipt,
           initiator_type: "user",
           initiator_key: to_string(fixture.user.id),
           command_id: fixture.command_id
         ) do
      nil ->
        nil

      receipt ->
        %{
          initiator_type: receipt.initiator_type,
          initiator_key: receipt.initiator_key,
          operation_ref: receipt.operation_ref,
          outcome: confirmation_outcome(receipt.confirmation)
        }
    end
  end

  defp confirmation_outcome(%{"data" => %{"outcome" => outcome}}) when is_binary(outcome),
    do: String.upcase(outcome)

  defp confirmation_outcome(_), do: nil

  defp reconcile(attempt, fixture) do
    receipt = receipt_evidence(fixture)

    events =
      Repo.all(
        from(e in Event,
          where:
            e.initiator_type == "user" and e.initiator_key == ^to_string(fixture.user.id) and
              e.command_id == ^fixture.command_id,
          select: %{
            http_request_id: e.http_request_id,
            event: e.event,
            operation_ref: e.operation_ref,
            outcome: e.outcome
          }
        )
      )

    matched =
      Enum.filter(
        events,
        &(not is_nil(attempt.request_id) and &1.http_request_id == attempt.request_id)
      )

    event =
      case matched do
        [event] -> event
        _ -> nil
      end

    final = initial_state(fixture)
    outcome = if receipt, do: receipt.outcome
    changed = final.voted != fixture.initial.voted
    actual_change = classify_change(fixture.initial_receipt, receipt, changed, attempt, event)
    execution_path = if event, do: event.event, else: "unknown"

    Map.merge(attempt, %{
      initiator_type: "user",
      initiator_key: to_string(fixture.user.id),
      article_id: fixture.article_id,
      initial_receipt: fixture.initial_receipt,
      receipt: receipt,
      operation_ref: if(receipt, do: receipt.operation_ref),
      execution_path: execution_path,
      event_count: length(matched),
      command_events: events,
      outcome: outcome,
      actual_change: actual_change,
      initial: fixture.initial,
      final: final
    })
  end

  defp classify_change(initial_receipt, receipt, changed, attempt, event) do
    cond do
      initial_receipt && receipt == initial_receipt && not changed ->
        0

      receipt && receipt.outcome == "CHANGED" && is_nil(initial_receipt) && changed ->
        1

      receipt && receipt.outcome == "UNCHANGED" && is_nil(initial_receipt) && not changed ->
        0

      is_nil(receipt) && not changed &&
          attempt.attempt_status in ["not_started", "not_started_after_checkout"] ->
        0

      is_nil(receipt) && not changed && event && event.event == "command.rolled_back" ->
        0

      true ->
        nil
    end
  end

  defp successful?(attempt),
    do: attempt.status == 200 and attempt.errors == [] and is_map(attempt.data)

  defp confirmed_in_window?(attempt) do
    attempt.actual_change == 1 and
      (attempt.execution_path == "command.committed" or successful?(attempt))
  end

  defp assert_expected(attempt, mode) do
    {path, outcome, change} =
      case mode do
        :replay -> {"command.recovered", "CHANGED", 0}
        :duplicate -> {"command.committed", "UNCHANGED", 0}
        _ -> {"command.committed", "CHANGED", 1}
      end

    assert successful?(attempt)
    assert attempt.receipt && attempt.receipt.outcome == outcome
    assert attempt.event_count == 1
    assert attempt.execution_path == path

    assert Enum.any?(
             attempt.command_events,
             &(&1.http_request_id == attempt.request_id and
                 &1.operation_ref == attempt.operation_ref)
           )

    assert attempt.data["commandId"] == attempt.command_id
    assert attempt.data["reactionOutcome"] == outcome
    assert attempt.actual_change == change
    assert attempt.final.voted == (mode != :withdrawal)
  end

  defp initial_state(fixture) do
    %{article_id: id, user: user} = fixture

    %{
      participant:
        Repo.exists?(
          from(p in ArticleParticipant, where: p.article_id == ^id and p.user_id == ^user.id)
        ),
      projection: Repo.exists?(from(p in PostReactionInfo, where: p.article_id == ^id)),
      voted:
        Repo.exists?(
          from(v in ArticleUpvote, where: v.article_id == ^id and v.user_id == ^user.id)
        )
    }
  end
end
