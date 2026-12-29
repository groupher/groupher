Code.require_file("../../../../../scripts/experiments/interaction-a0/boundary.exs", __DIR__)
Code.require_file("../../../../../scripts/experiments/interaction-a0/runtime.exs", __DIR__)
Code.require_file("../../../../../scripts/experiments/interaction-a0/fairness.exs", __DIR__)

defmodule InteractionA0.FairnessRecoveryTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  alias InteractionA0.BackgroundRepo, as: Repo
  alias InteractionA0.Background, as: B
  @moduletag :performance
  @moduletag skip:
               System.get_env("TEST_REF_ISOLATED") != "1" or
                 System.get_env("A0_FAIRNESS_RECOVER_RUN") == nil
  @moduletag timeout: 180_000

  setup_all do
    target = Application.fetch_env!(:groupher_server, :managed_database_target)
    assert target[:database] == "groupher_groupher_d6af7f10_d6af7f107ce11860_test"
    {:ok, runtime} = InteractionA0.Runtime.prepare()
    on_exit(fn -> InteractionA0.Runtime.restore(runtime) end)

    start_supervised!(
      {Oban,
       name: :a0_fair_oban,
       repo: Repo,
       prefix: InteractionA0.Runtime.jobs_prefix(),
       testing: :disabled,
       plugins: [],
       queues: [a0_fair_dispatch: 2, a0_fair_stats: 2, a0_fair_preview: 1]}
    )

    :ok
  end

  test "new process resumes previously committed real domain backlog without any new input" do
    run = System.fetch_env!("A0_FAIRNESS_RECOVER_RUN")
    report = System.fetch_env!("A0_FAIRNESS_RECOVERY_REPORT")
    refute File.exists?(report)

    ids =
      Repo.all(
        from(s in "a0_fair_services",
          where: s.run_id == type(^run, Ecto.UUID),
          distinct: s.article_id,
          select: s.article_id
        )
      )
      |> Enum.map(&B.uuid/1)

    assert length(ids) == 3

    source_query =
      from(e in "a0_boundary_events", where: e.article_id in type(^ids, {:array, Ecto.UUID}))

    source_count = Repo.aggregate(source_query, :count)
    assert source_count >= 1_000_000
    before = pending(ids)
    assert before.dispatch > 0
    before_services = services(run)
    projections_before = projections(ids)

    File.write!(
      report <> ".before.json",
      Jason.encode!(%{
        run: run,
        targets: ids,
        source_events: source_count,
        pending: before,
        services: before_services,
        projections: projections_before
      }) <> "\n"
    )

    started = System.monotonic_time(:microsecond)
    child = {:recover_ready, run}

    start_supervised!(
      Supervisor.child_spec(
        {InteractionA0.FairnessScanner, run: run, strategy: "ready", targets: ids},
        id: child
      )
    )

    await(fn -> pending(ids) == %{dispatch: 0, stats: 0, preview: 0} end)
    recovery_us = System.monotonic_time(:microsecond) - started
    stop_supervised!(child)

    await(fn ->
      not Repo.exists?(
        from(j in Oban.Job,
          prefix: "a0_boundary_jobs",
          where:
            fragment("?->>'run'", j.args) == ^run and
              j.state in ["available", "executing", "scheduled", "retryable"]
        )
      )
    end)

    assert Repo.aggregate(source_query, :count) == source_count
    after_services = services(run)

    for stage <- ["dispatch", "stats"] do
      assert Enum.sum(for s <- after_services, s.stage == stage, do: s.units) == source_count
    end

    final = projections(ids)

    assert Enum.all?(final, fn row ->
             row.stats_count == 1 and row.requested == row.applied and length(row.members) == 1
           end)

    result = %{
      run: run,
      source_events: source_count,
      pending_before: before,
      recovery_us: recovery_us,
      pending_after: pending(ids),
      projections: final,
      services: after_services,
      new_input_events: 0,
      scope:
        "supplementary restart recovery of existing failed million-ready cohort; original 180-second failure remains failed"
    }

    File.write!(report, Jason.encode!(result) <> "\n")

    {todos, _} =
      Repo.delete_all(
        from(t in "a0_boundary_todos", where: t.article_id in type(^ids, {:array, Ecto.UUID}))
      )

    {events, _} = Repo.delete_all(source_query)
    assert todos == source_count and events == source_count
    File.write!(report <> ".cleanup.json", Jason.encode!(%{events: events, todos: todos}) <> "\n")
  end

  defp pending(ids) do
    Map.new(
      for stage <- ["dispatch", "stats", "preview"] do
        query = InteractionA0.Fairness.pending_query(stage, ids)
        {String.to_existing_atom(stage), Repo.aggregate(exclude(query, :order_by), :count)}
      end
    )
  end

  defp services(run) do
    Repo.all(
      from(s in "a0_fair_services",
        where: s.run_id == type(^run, Ecto.UUID),
        order_by: s.id,
        select: map(s, [:stage, :article_id, :units, :started_at, :finished_at, :job_id, :lane])
      )
    )
    |> Enum.map(&Map.update!(&1, :article_id, fn id -> B.uuid(id) end))
  end

  defp projections(ids) do
    for target <- ids do
      stats =
        Repo.one!(
          from(s in "a0_boundary_stats",
            where: s.article_id == type(^target, Ecto.UUID),
            select: s.count
          )
        )

      row =
        Repo.one!(
          from(p in "a0_boundary_previews",
            where: p.article_id == type(^target, Ecto.UUID),
            select: map(p, [:requested, :applied, :members, :published_at])
          )
        )

      Map.merge(row, %{article_id: target, stats_count: stats})
    end
  end

  defp await(fun, deadline \\ System.monotonic_time(:millisecond) + 60_000) do
    unless fun.() do
      assert System.monotonic_time(:millisecond) < deadline,
             "restart recovery exceeded observation bound"

      Process.sleep(50)
      await(fun, deadline)
    end
  end
end
