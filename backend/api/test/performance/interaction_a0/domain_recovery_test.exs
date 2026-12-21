Code.require_file("../../../../../scripts/experiments/interaction-a0/boundary.exs", __DIR__)
Code.require_file("../../../../../scripts/experiments/interaction-a0/runtime.exs", __DIR__)

defmodule InteractionA0.DomainRecoveryTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  import Phoenix.ConnTest
  import Plug.Conn
  import GroupherServer.Support.Factory
  import GroupherServer.Test.ConnSimulator
  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.ArticleBinding
  alias InteractionA0.BackgroundRepo, as: Bg
  alias InteractionA0.Background, as: B
  @endpoint InteractionA0.Endpoint
  @moduletag :performance
  @moduletag skip:
               System.get_env("TEST_REF_ISOLATED") != "1" or
                 System.get_env("A0_DOMAIN_RECOVERY") != "1"
  @moduletag timeout: 180_000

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

    :ok
  end

  test "real Dispatcher append behind claimed Preview preserves the final no-change generation" do
    {article, path, first, second} = fixture()
    request(path, first)
    assert {:ok, 1} = B.dispatch(500, article.id)
    parent = self()
    ref = make_ref()

    attach(ref, fn meta ->
      if Process.get(ref) && meta[:source] == "a0_boundary_previews" &&
           String.contains?(to_string(meta[:query]), "FOR UPDATE") do
        send(parent, {:preview_claimed, self(), Process.get({ref, :backend})})

        receive do
          {:publish, ^ref} -> :ok
        after
          5000 -> raise "Preview claim barrier not released"
        end
      end
    end)

    supervisor = start_supervised!(Task.Supervisor)

    old =
      Task.Supervisor.async_nolink(supervisor, fn ->
        Bg.checkout(fn ->
          Process.put({ref, :backend}, backend(Bg))
          Process.put(ref, true)
          B.preview(article.id)
        end)
      end)

    assert_receive {:preview_claimed, old_pid, old_backend}, 5000
    started = System.monotonic_time(:microsecond)
    request(path, second)
    foreground_us = System.monotonic_time(:microsecond) - started

    dispatcher =
      Task.Supervisor.async_nolink(supervisor, fn ->
        Bg.checkout(fn ->
          send(parent, {:dispatcher_backend, backend(Bg)})
          B.dispatch(500, article.id)
        end)
      end)

    assert_receive {:dispatcher_backend, dispatcher_backend}, 5000
    await(fn -> old_backend in blockers(dispatcher_backend) end)
    assert Task.yield(old, 0) == nil
    send(old_pid, {:publish, ref})
    assert {:ok, 1} = Task.await(old, 5000)
    assert {:ok, 1} = Task.await(dispatcher, 5000)
    :telemetry.detach(ref)
    assert %{requested: 2, applied: 1, revision: 1} = preview(article.id)
    assert length(preview(article.id).members) == 2
    source_count = source_count(article.id)
    assert source_count == 2
    resumed = System.monotonic_time(:microsecond)
    start_scanner()

    await(fn ->
      preview(article.id).requested == preview(article.id).applied and stats(article.id) == 2
    end)

    flush_us = System.monotonic_time(:microsecond) - resumed
    assert source_count(article.id) == source_count
    assert %{requested: 2, applied: 2, revision: 1} = preview(article.id)

    events =
      Repo.all(
        from(e in "a0_boundary_preview_publication_events",
          where: e.article_id == type(^article.id, Ecto.UUID),
          order_by: e.generation,
          select: %{generation: e.generation, revision: e.revision, changed: e.changed}
        )
      )

    assert events == [
             %{generation: 1, revision: 1, changed: true},
             %{generation: 2, revision: 1, changed: false}
           ]

    stop_scanner()

    record("preview-append", %{
      foreground_us: foreground_us,
      blocked_dispatcher_backend: dispatcher_backend,
      preview_backend: old_backend,
      sources: source_count,
      final_preview: preview(article.id),
      publication_events: events,
      final_stats: stats(article.id),
      final_flush_us: flush_us,
      new_business_input_after_second_command: 0
    })
  end

  test "real Oban Stats worker kill rolls back publication then retries the same job without new input" do
    {article, path, first, _} = fixture()
    request(path, first)
    parent = self()
    ref = make_ref()
    once = :atomics.new(1, [])

    attach(ref, fn meta ->
      if meta[:source] == "a0_boundary_stats" &&
           String.starts_with?(to_string(meta[:query]), "UPDATE") &&
           :atomics.compare_exchange(once, 1, 0, 1) == :ok do
        send(parent, {:stats_written_uncommitted, self()})

        receive do
          :release -> :ok
        after
          5000 -> raise "Stats crash barrier not killed"
        end
      end
    end)

    start_scanner()
    assert_receive {:stats_written_uncommitted, worker}, 5000
    stop_scanner()
    assert stats(article.id) == nil

    assert [job] =
             Repo.all(
               from(j in Oban.Job,
                 prefix: "a0_boundary_jobs",
                 where: j.state == "executing" and fragment("?->>'role'", j.args) == "stats",
                 select: %{id: j.id, attempt: j.attempt}
               )
             )

    assert job.attempt == 1
    started = System.monotonic_time(:microsecond)
    Process.exit(worker, :kill)
    :telemetry.detach(ref)

    await(fn ->
      row = Repo.get!(Oban.Job, job.id, prefix: "a0_boundary_jobs")
      row.state in ["retryable", "scheduled", "discarded", "cancelled"]
    end)

    assert stats(article.id) == nil

    assert Repo.aggregate(
             from(e in "a0_boundary_publication_events",
               where: e.article_id == type(^article.id, Ecto.UUID)
             ),
             :count
           ) == 0

    assert pending_stats(article.id) == 1

    record("stats-crash-before-retry", %{
      job: job,
      stats: nil,
      publication_events: 0,
      pending_stats: 1,
      committed_sources: source_count(article.id)
    })

    start_scanner()

    await(fn ->
      row = Repo.get!(Oban.Job, job.id, prefix: "a0_boundary_jobs")

      row.state == "completed" and row.attempt >= 2 and stats(article.id) == 1 and
        preview(article.id) != nil and
        preview(article.id).applied == preview(article.id).requested
    end)

    recovered_us = System.monotonic_time(:microsecond) - started
    assert pending_stats(article.id) == 0
    assert source_count(article.id) == 1

    assert Repo.aggregate(
             from(e in "a0_boundary_publication_events",
               where: e.article_id == type(^article.id, Ecto.UUID)
             ),
             :count
           ) == 1

    final_job = Repo.get!(Oban.Job, job.id, prefix: "a0_boundary_jobs")
    stop_scanner()

    record("stats-crash-recovered", %{
      job_id: job.id,
      final_attempt: final_job.attempt,
      recovered_us: recovered_us,
      final_stats: stats(article.id),
      preview: preview(article.id),
      committed_sources: 1,
      publication_events: 1,
      new_business_input: 0
    })
  end

  defp attach(ref, fun) do
    :ok =
      :telemetry.attach(
        ref,
        Bg.config()[:telemetry_prefix] ++ [:query],
        fn _, _, meta, _ -> fun.(meta) end,
        nil
      )

    on_exit(fn -> :telemetry.detach(ref) end)
  end

  defp start_scanner,
    do: start_supervised!({InteractionA0.BackgroundScanner, group: :g4, poll_ms: 50})

  defp stop_scanner, do: stop_supervised!(InteractionA0.BackgroundScanner)

  defp backend(repo),
    do:
      repo.one!(
        from(a in "pg_stat_activity", where: a.pid == fragment("pg_backend_pid()"), select: a.pid)
      )

  defp blockers(pid),
    do:
      Repo.one!(
        from(a in "pg_stat_activity",
          where: a.pid == ^pid,
          select: fragment("pg_blocking_pids(?)", a.pid)
        )
      )

  defp stats(target),
    do:
      Repo.one(
        from(s in "a0_boundary_stats",
          where: s.article_id == type(^target, Ecto.UUID),
          select: s.count
        )
      )

  defp preview(target),
    do:
      Repo.one(
        from(p in "a0_boundary_previews",
          where: p.article_id == type(^target, Ecto.UUID),
          select: map(p, [:requested, :applied, :revision, :members])
        )
      )

  defp source_count(target),
    do:
      Repo.aggregate(
        from(e in "a0_boundary_events", where: e.article_id == type(^target, Ecto.UUID)),
        :count
      )

  defp pending_stats(target),
    do:
      Repo.aggregate(
        from(t in "a0_boundary_todos",
          where: t.article_id == type(^target, Ecto.UUID) and t.done == false
        ),
        :count
      )

  defp await(fun, deadline \\ System.monotonic_time(:millisecond) + 120_000) do
    unless fun.() do
      assert System.monotonic_time(:millisecond) < deadline, "domain recovery observation expired"
      Process.sleep(10)
      await(fun, deadline)
    end
  end

  defp record(name, data) do
    File.write!(
      System.fetch_env!("A0_DOMAIN_RECOVERY_REPORT") <> "." <> name <> ".json",
      Jason.encode!(data) <> "\n"
    )
  end

  defp fixture do
    {:ok, owner} = user()
    {:ok, first} = user()
    {:ok, second} = user()
    {:ok, community} = mock_community(owner)
    {_, article, _, _} = mock_article(:post, community, owner)
    binding = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)

    {article, %{community: community.slug, thread: "POST", innerId: to_string(binding.inner_id)},
     first, second}
  end

  defp request(path, actor) do
    document =
      File.read!(Path.join(System.fetch_env!("SCENARIO_GRAPHQL_DIR"), "UpvotePost.graphql"))

    response =
      simu_conn(:user, actor)
      |> put_private(:a0_group, :g4)
      |> post("/graphql", %{
        query: document,
        operationName: "UpvotePost",
        variables: %{article: path, commandId: Ecto.UUID.generate()}
      })
      |> json_response(200)

    assert response["errors"] in [nil, []], inspect(response)
    assert response["data"]["upvotePost"]["reactionOutcome"] == "CHANGED"
  end

  defp user do
    key = Ecto.UUID.generate() |> String.replace("-", "")

    db_insert(
      :user,
      mock_attrs(:user, %{login: "r" <> String.slice(key, 0, 17), email: key <> "@example.test"})
    )
  end
end
