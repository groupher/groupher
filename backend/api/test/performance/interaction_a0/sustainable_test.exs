Code.require_file("../../../../../scripts/experiments/interaction-a0/boundary.exs", __DIR__)
Code.require_file("../../../../../scripts/experiments/interaction-a0/runtime.exs", __DIR__)
Code.require_file("../../../../../scripts/experiments/interaction-a0/prior-state.exs", __DIR__)
Code.require_file("../../../../../scripts/experiments/interaction-a0/test-response.exs", __DIR__)

defmodule InteractionA0.SustainableTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  import Phoenix.ConnTest
  import Plug.Conn
  import GroupherServer.Support.Factory
  import GroupherServer.Test.ConnSimulator
  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.{ArticleBinding, ArticleUpvote, CommandReceipt}
  alias InteractionA0.BackgroundRepo, as: Bg
  @endpoint InteractionA0.Endpoint
  @moduletag :performance
  @moduletag skip:
               System.get_env("TEST_REF_ISOLATED") != "1" or
                 System.get_env("A0_SUSTAINABLE") != "1"
  @moduletag timeout: 480_000
  @duration_us 300_000_000

  setup_all do
    target = Application.fetch_env!(:groupher_server, :managed_database_target)
    assert target[:database] == "groupher_groupher_d6af7f10_d6af7f107ce11860_test"
    {:ok, runtime} = InteractionA0.Runtime.prepare()
    on_exit(fn -> InteractionA0.Runtime.restore(runtime) end)

    start_supervised!(
      {Oban,
       name: :a0_boundary_oban,
       repo: Bg,
       prefix: InteractionA0.Runtime.jobs_prefix(),
       testing: :disabled,
       plugins: [],
       queues: [a0_boundary_dispatch: 1, a0_boundary_stats: 2, a0_boundary_preview: 1]}
    )

    start_supervised!({InteractionA0.BackgroundScanner, group: :g4, poll_ms: 50})
    :ok
  end

  test "twenty four bounded actor lanes sustain real toggles for at least three hundred seconds" do
    {:ok, owner} = user()
    {:ok, community} = mock_community(owner)
    {_, article, _, _} = mock_article(:post, community, owner)
    binding = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)
    path = %{community: community.slug, thread: "POST", innerId: to_string(binding.inner_id)}

    actors =
      for _ <- 1..24 do
        {:ok, actor} = user()
        actor
      end

    docs =
      Map.new(["UpvotePost", "UndoUpvotePost"], fn name ->
        {name,
         File.read!(Path.join(System.fetch_env!("SCENARIO_GRAPHQL_DIR"), name <> ".graphql"))}
      end)

    {:ok, template} = InteractionA0.PriorState.template(article, owner)

    for actor <- actors,
        do: assert({:ok, 1} = InteractionA0.PriorState.seed_member(article, actor, template))

    for actor <- actors ++ Enum.take(actors, 8) do
      assert issue(path, actor, false, docs).ok
      assert issue(path, actor, true, docs).ok
    end

    assert drain(article.id, now() + 60_000_000).pending_units == 0
    baseline = ledger_counts(article.id, actors)
    counters = :counters.new(3, [])
    stop = :atomics.new(1, [])
    rows = :ets.new(__MODULE__, [:set, :public, write_concurrency: true])
    on_exit(fn -> if :ets.info(rows) != :undefined, do: :ets.delete(rows) end)
    started = now()
    deadline = started + @duration_us

    tasks =
      for actor <- actors do
        Task.async(fn -> loop(path, actor, false, docs, deadline, rows, counters, stop) end)
      end

    samples = sample_until(article.id, started, deadline, counters, [])
    lanes = Enum.map(tasks, &Task.await(&1, 60_000))
    input_stopped = now()
    drained = drain(article.id, input_stopped + 10_000_000)
    drain_us = now() - input_stopped
    after_counts = ledger_counts(article.id, actors)

    totals = %{
      attempted: :counters.get(counters, 1),
      changed: :counters.get(counters, 2),
      failed: :counters.get(counters, 3)
    }

    attempts = :ets.tab2list(rows) |> Enum.map(&elem(&1, 1))
    :ets.delete(rows)
    trace = System.fetch_env!("A0_SUSTAINABLE_REPORT") <> ".attempts.ndjson"
    {:ok, file} = File.open(trace, [:write])
    for attempt <- attempts, do: IO.binwrite(file, Jason.encode!(attempt) <> "\n")
    File.close(file)
    confirmed_in_window = Enum.count(attempts, &(&1.ok and &1.finished_us < deadline))

    expected =
      Repo.aggregate(from(f in ArticleUpvote, where: f.article_id == ^article.id), :count)

    stats =
      Repo.one(
        from(s in "a0_boundary_stats",
          where: s.article_id == type(^article.id, Ecto.UUID),
          select: %{count: s.count, cardinality: fragment("rb64_cardinality(?)", s.user_ids)}
        )
      )

    failures = InteractionA0.ConsumerProgress.metrics([article.id])

    job_errors =
      Bg.aggregate(
        from(j in Oban.Job,
          where:
            fragment("?->>'group'", j.args) == "g4" and fragment("cardinality(?)", j.errors) > 0
        ),
        :count,
        prefix: InteractionA0.Runtime.jobs_prefix()
      )

    blocks =
      for block <- 0..2 do
        subset = Enum.filter(samples, &(div(&1.elapsed_us, 100_000_000) == block))
        trend(subset, block)
      end

    persistent_growth =
      Enum.all?(blocks, &(&1.slope_units_per_second > 0)) and
        List.last(blocks).mean_pending > hd(blocks).mean_pending

    report = %{
      duration_us: input_stopped - started,
      configured_input_us: @duration_us,
      first_request_started_us: Enum.min(Enum.map(attempts, & &1.started_us), fn -> nil end),
      last_request_started_us: Enum.max(Enum.map(attempts, & &1.started_us), fn -> nil end),
      actors: 24,
      target_count: 1,
      warmup_changes: 64,
      totals: totals,
      confirmed_in_window: confirmed_in_window,
      changes_per_second: confirmed_in_window / 300,
      samples: samples,
      blocks: blocks,
      persistent_growth_detected: persistent_growth,
      drain_observed_us: drain_us,
      drain_completed_us: if(drained.pending_units == 0, do: drain_us),
      final_pending: drained,
      baseline_ledger: baseline,
      final_ledger: after_counts,
      final_facts: expected,
      final_stats: stats,
      domain_failures: failures,
      oban_jobs_with_errors: job_errors,
      lane_results: lanes,
      trace: trace,
      scope: "真实G4 GraphQL加撤，24个独立串行账号，无预建大量用户；活跃Fact集合至多24。不是唯一用户持续增长的大Bitmap负载或全消费者吞吐",
      sampling: "每秒依次读取来源、待办和Preview，不是假装跨模型一致快照；pending_units是不同阶段工作单位，不是唯一事件数",
      trend_rule: "执行前固定：三个连续100s段斜率全为正且末段均值高于首段，标记持续增长；保留全部原始点供复核，不外推无限时长"
    }

    File.write!(System.fetch_env!("A0_SUSTAINABLE_REPORT"), Jason.encode!(report) <> "\n")
    assert input_stopped - started >= @duration_us
    assert totals.failed == 0 and totals.attempted == totals.changed
    assert after_counts.receipts - baseline.receipts == totals.changed
    assert after_counts.sources - baseline.sources == totals.changed
    assert drained.pending_units == 0
    assert failures.failure_count == 0 and job_errors == 0
    assert stats == %{count: expected, cardinality: expected}
    assert Enum.all?(blocks, &(&1.samples >= 80))
    refute persistent_growth
    assert Enum.max(Enum.map(samples, & &1.oldest_upper_ms)) <= 5000
  end

  defp loop(path, actor, active, docs, deadline, rows, counters, stop) do
    if now() < deadline and :atomics.get(stop, 1) == 0 do
      :counters.add(counters, 1, 1)
      result = issue(path, actor, active, docs)
      :ets.insert(rows, {result.command_id, result})
      :counters.add(counters, if(result.ok, do: 2, else: 3), 1)
      if not result.ok, do: :atomics.put(stop, 1, 1)

      loop(
        path,
        actor,
        if(result.ok, do: not active, else: active),
        docs,
        deadline,
        rows,
        counters,
        stop
      )
    else
      {:message_queue_len, mailbox_messages} = Process.info(self(), :message_queue_len)
      %{actor: actor.id, last_confirmed_active: active, mailbox_messages: mailbox_messages}
    end
  end

  defp issue(path, actor, active, docs) do
    command = Ecto.UUID.generate()
    operation = if active, do: "UndoUpvotePost", else: "UpvotePost"
    field = if active, do: "undoUpvotePost", else: "upvotePost"
    started = now()

    try do
      body =
        Repo.checkout(fn ->
          simu_conn(:user, actor)
          |> put_private(:a0_group, :g4)
          |> post("/graphql", %{
            query: docs[operation],
            operationName: operation,
            variables: %{article: path, commandId: command}
          })
          |> InteractionA0.TestResponse.consume()
          |> json_response(200)
        end)

      result = get_in(body, ["data", field])

      ok =
        body["errors"] in [nil, []] and is_map(result) and result["reactionOutcome"] == "CHANGED" and
          get_in(result, ["interactionState", "viewerHasUpvoted"]) == not active

      %{
        command_id: command,
        actor: actor.id,
        operation: operation,
        ok: ok,
        started_us: started,
        finished_us: now(),
        error_class: if(ok, do: nil, else: "graphql_or_confirmation")
      }
    rescue
      error ->
        %{
          command_id: command,
          actor: actor.id,
          operation: operation,
          ok: false,
          started_us: started,
          finished_us: now(),
          error_class: inspect(error.__struct__)
        }
    end
  end

  defp sample_until(target, started, deadline, counters, acc) do
    if now() < deadline do
      at = now()

      sample =
        Map.merge(pending(target), %{
          elapsed_us: at - started,
          changed: :counters.get(counters, 2),
          failed: :counters.get(counters, 3)
        })

      progress = System.fetch_env!("A0_SUSTAINABLE_REPORT") <> ".progress.json"
      File.write!(progress, Jason.encode!(sample) <> "\n")
      Process.sleep(max(0, div(at + 1_000_000 - now(), 1000)))
      sample_until(target, started, deadline, counters, [sample | acc])
    else
      Enum.reverse(acc)
    end
  end

  defp pending(target) do
    source =
      Repo.one(
        from(e in "a0_boundary_events",
          where: e.article_id == type(^target, Ecto.UUID) and e.dispatched == false,
          select: %{count: count(), oldest: type(min(e.occurred_at), :utc_datetime_usec)}
        )
      )

    todo =
      Repo.one(
        from(t in "a0_boundary_todos",
          join: e in "a0_boundary_events",
          on: e.id == t.event_id,
          where: t.article_id == type(^target, Ecto.UUID) and t.done == false,
          select: %{count: count(), oldest: type(min(e.occurred_at), :utc_datetime_usec)}
        )
      )

    preview =
      Repo.one(
        from(p in "a0_boundary_previews",
          where: p.article_id == type(^target, Ecto.UUID) and p.requested > p.applied,
          select: type(p.oldest_at, :utc_datetime_usec)
        )
      )

    age =
      [source.oldest, todo.oldest, preview]
      |> Enum.reject(&is_nil/1)
      |> Enum.map(&max(0, DateTime.diff(DateTime.utc_now(), &1, :millisecond)))
      |> Enum.max(fn -> 0 end)

    %{
      source: source.count,
      stats: todo.count,
      preview: if(preview, do: 1, else: 0),
      pending_units: source.count + todo.count + if(preview, do: 1, else: 0),
      oldest_upper_ms: age
    }
  end

  defp drain(target, deadline) do
    p = pending(target)

    if p.pending_units == 0 or now() >= deadline do
      p
    else
      Process.sleep(20)
      drain(target, deadline)
    end
  end

  defp ledger_counts(target, actors) do
    keys = Enum.map(actors, &to_string(&1.id))

    %{
      receipts:
        Repo.aggregate(
          from(r in CommandReceipt,
            where: r.initiator_type == "user" and r.initiator_key in ^keys
          ),
          :count
        ),
      sources:
        Repo.aggregate(
          from(e in "a0_boundary_events", where: e.article_id == type(^target, Ecto.UUID)),
          :count
        )
    }
  end

  defp trend([], block),
    do: %{block: block, samples: 0, mean_pending: nil, slope_units_per_second: 0.0}

  defp trend(rows, block) do
    n = length(rows)
    mx = Enum.sum(Enum.map(rows, fn row -> row.elapsed_us / 1_000_000 end)) / n
    my = Enum.sum(Enum.map(rows, & &1.pending_units)) / n
    variance = Enum.sum(Enum.map(rows, &:math.pow(&1.elapsed_us / 1_000_000 - mx, 2)))

    covariance =
      Enum.sum(Enum.map(rows, &((&1.elapsed_us / 1_000_000 - mx) * (&1.pending_units - my))))

    %{
      block: block,
      samples: n,
      mean_pending: my,
      slope_units_per_second: if(variance > 0, do: covariance / variance, else: 0.0)
    }
  end

  defp now, do: System.monotonic_time(:microsecond)

  defp user do
    key = Ecto.UUID.generate() |> String.replace("-", "")

    db_insert(
      :user,
      mock_attrs(:user, %{login: "s" <> String.slice(key, 0, 17), email: key <> "@example.test"})
    )
  end
end
