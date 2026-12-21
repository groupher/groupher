Code.require_file("../../../../../scripts/experiments/interaction-a0/boundary.exs", __DIR__)
Code.require_file("../../../../../scripts/experiments/interaction-a0/runtime.exs", __DIR__)

defmodule InteractionA0.PoisonStatsMigration do
  use Ecto.Migration

  def up do
    target = System.fetch_env!("A0_POISON_STATS_TARGET")
    Ecto.UUID.dump!(target)

    create(
      constraint(:a0_boundary_stats, :a0_poison_stats_target,
        check: "article_id <> '#{target}'::uuid"
      )
    )
  end

  def down, do: drop(constraint(:a0_boundary_stats, :a0_poison_stats_target))
end

defmodule InteractionA0.PoisonPreviewMigration do
  use Ecto.Migration

  def up do
    target = System.fetch_env!("A0_POISON_PREVIEW_TARGET")
    Ecto.UUID.dump!(target)

    create(
      constraint(:a0_boundary_previews, :a0_poison_preview_target,
        check: "article_id <> '#{target}'::uuid OR cardinality(members) = 0"
      )
    )
  end

  def down, do: drop(constraint(:a0_boundary_previews, :a0_poison_preview_target))
end

defmodule InteractionA0.DomainFailureTest do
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
  @version 20_991_231_000_001
  @moduletag :performance
  @moduletag skip:
               System.get_env("TEST_REF_ISOLATED") != "1" or
                 System.get_env("A0_DOMAIN_FAILURE") != "1"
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

  test "permanent Stats failure survives append, isolates ordinary target and only domain requeue advances generation" do
    {:ok, owner} = user()
    {:ok, first} = user()
    {:ok, second} = user()
    {:ok, third} = user()
    {:ok, community} = mock_community(owner)

    [poison, ordinary] =
      for _ <- 1..2 do
        {_, article, _, _} = mock_article(:post, community, owner)
        binding = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)

        %{
          id: article.id,
          path: %{community: community.slug, thread: "POST", innerId: to_string(binding.inner_id)}
        }
      end
      |> Enum.sort_by(& &1.id)

    System.put_env("A0_POISON_STATS_TARGET", poison.id)
    assert :ok = Ecto.Migrator.up(Repo, @version, InteractionA0.PoisonStatsMigration, log: false)

    on_exit(fn ->
      Ecto.Migrator.down(Repo, @version, InteractionA0.PoisonStatsMigration, log: false)
      System.delete_env("A0_POISON_STATS_TARGET")
    end)

    request(poison.path, first)
    assert {:ok, 1} = B.dispatch(500, poison.id)

    {:ok, wakeup} =
      %{group: "g4", role: "stats"}
      |> InteractionA0.BackgroundWorker.new(max_attempts: 1)
      |> then(&Oban.insert(:a0_boundary_oban, &1))

    await(fn -> job(wakeup.id).state == "completed" end)

    assert %{failed: true, attempts: 1, generation: 1, reason_code: "check_violation"} =
             InteractionA0.ConsumerProgress.state("stats", poison.id)

    assert stats(poison.id) == nil and pending(poison.id) == 1
    request(poison.path, second)
    request(ordinary.path, third)
    assert {:ok, 2} = B.dispatch(500)
    start_supervised!({InteractionA0.BackgroundScanner, group: :g4, poll_ms: 50})
    await(fn -> stats(ordinary.id) == 1 end)

    assert %{failed: true, attempts: 1, generation: 1} =
             InteractionA0.ConsumerProgress.state("stats", poison.id)

    assert stats(poison.id) == nil and pending(poison.id) == 2
    assert pending(ordinary.id) == 0
    # 即使故障已移除，追加和补扫也不能自行解除 Failed。
    assert :ok =
             Ecto.Migrator.down(Repo, @version, InteractionA0.PoisonStatsMigration, log: false)

    assert B.targets(:g4, 25) == []

    assert {:ok, :skipped} =
             InteractionA0.ConsumerProgress.run("stats", poison.id, fn ->
               flunk("Failed target executed without domain requeue")
             end)

    before = InteractionA0.ConsumerProgress.state("stats", poison.id)

    assert %{failure_count: 1, failed_targets: 1} =
             InteractionA0.ConsumerProgress.metrics([poison.id, ordinary.id])

    record("before-recovery", %{
      status: "permanent_failure_isolated",
      failed_progress: before,
      pending_poison: 2,
      pending_ordinary: 0,
      stats_poison: nil,
      stats_ordinary: 1,
      wakeup_job_id: wakeup.id,
      wakeup_state: job(wakeup.id).state
    })

    restarted = System.monotonic_time(:microsecond)
    assert {:ok, 2} = InteractionA0.ConsumerProgress.requeue("stats", poison.id)

    assert {:error, :stale_generation} =
             InteractionA0.ConsumerProgress.run(
               "stats",
               poison.id,
               fn -> flunk("old generation executed") end,
               generation: before.generation
             )

    assert {:error, :stale_generation} =
             InteractionA0.ConsumerProgress.record_failure(
               "stats",
               poison.id,
               before.generation,
               :deleted
             )

    await(fn -> stats(poison.id) == 2 and stats(ordinary.id) == 1 end)
    recovered_us = System.monotonic_time(:microsecond) - restarted

    assert {:error, :stale_generation} =
             InteractionA0.ConsumerProgress.record_failure(
               "stats",
               poison.id,
               2,
               :deleted
             )

    assert pending(poison.id) == 0 and pending(ordinary.id) == 0

    await(fn ->
      Bg.aggregate(
        from(p in "a0_boundary_previews",
          where:
            p.article_id in type(^[poison.id, ordinary.id], {:array, Ecto.UUID}) and
              p.requested > p.applied
        ),
        :count
      ) == 0
    end)

    stop_supervised!(InteractionA0.BackgroundScanner)

    record("after-recovery", %{
      status: "domain_requeue_recovered_without_business_input",
      sources: 3,
      pending_poison: 0,
      pending_ordinary: 0,
      stats_poison: 2,
      stats_ordinary: 1,
      recovery_us: recovered_us,
      new_business_input_after_retry: 0,
      progress: InteractionA0.ConsumerProgress.state("stats", poison.id),
      note:
        "Domain Failed retained across append; ordinary target progressed; explicit domain requeue fenced out old generation."
    })
  end

  test "Preview permanent failure does not stop Stats or another Preview and append retains Failed" do
    {:ok, owner} = user()
    {:ok, first} = user()
    {:ok, second} = user()
    {:ok, community} = mock_community(owner)

    [poison, ordinary] =
      for _ <- 1..2 do
        {_, article, _, _} = mock_article(:post, community, owner)
        binding = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)

        %{
          id: article.id,
          path: %{community: community.slug, thread: "POST", innerId: to_string(binding.inner_id)}
        }
      end
      |> Enum.sort_by(& &1.id)

    version = 20_991_231_000_002
    System.put_env("A0_POISON_PREVIEW_TARGET", poison.id)
    assert :ok = Ecto.Migrator.up(Repo, version, InteractionA0.PoisonPreviewMigration, log: false)

    on_exit(fn ->
      Ecto.Migrator.down(Repo, version, InteractionA0.PoisonPreviewMigration, log: false)
      System.delete_env("A0_POISON_PREVIEW_TARGET")
    end)

    request(poison.path, first)
    start_supervised!({InteractionA0.BackgroundScanner, group: :g4, poll_ms: 50})

    await(fn ->
      match?(%{failed: true}, InteractionA0.ConsumerProgress.state("preview", poison.id))
    end)

    assert stats(poison.id) == 1
    request(poison.path, second)
    request(ordinary.path, first)

    await(fn ->
      stats(poison.id) == 2 and stats(ordinary.id) == 1 and
        match?(%{applied: 1}, preview(ordinary.id))
    end)

    assert %{failed: true, attempts: 1, generation: 1} =
             InteractionA0.ConsumerProgress.state("preview", poison.id)

    assert %{requested: 2, applied: 0, revision: 0, members: []} = preview(poison.id)

    assert %{failure_count: 1, failed_targets: 1} =
             InteractionA0.ConsumerProgress.metrics([poison.id, ordinary.id])

    record("preview-before-recovery", %{
      failed: InteractionA0.ConsumerProgress.state("preview", poison.id),
      poison: preview(poison.id),
      ordinary: preview(ordinary.id),
      stats_poison: 2,
      stats_ordinary: 1
    })

    assert :ok =
             Ecto.Migrator.down(Repo, version, InteractionA0.PoisonPreviewMigration, log: false)

    assert {:ok, 2} = InteractionA0.ConsumerProgress.requeue("preview", poison.id)
    await(fn -> match?(%{requested: 2, applied: 2}, preview(poison.id)) end)
    assert length(preview(poison.id).members) == 2
    assert preview(poison.id).revision == 1
    stop_supervised!(InteractionA0.BackgroundScanner)

    record("preview-after-recovery", %{
      progress: InteractionA0.ConsumerProgress.state("preview", poison.id),
      preview: preview(poison.id),
      source_events: 3,
      new_business_input_after_requeue: 0
    })
  end

  test "transient publication rollbacks retain cumulative attempts and become Failed at three" do
    {:ok, owner} = user()
    {:ok, actor} = user()
    {:ok, community} = mock_community(owner)
    {_, article, _, _} = mock_article(:post, community, owner)
    binding = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)
    path = %{community: community.slug, thread: "POST", innerId: to_string(binding.inner_id)}
    request(path, actor)
    assert {:ok, 1} = B.dispatch(500, article.id)

    failures =
      for attempt <- 1..3 do
        await(fn ->
          Bg.exists?(
            InteractionA0.ConsumerProgress.eligible(
              from(t in "a0_boundary_todos",
                where: t.article_id == type(^article.id, Ecto.UUID) and t.done == false
              ),
              "stats"
            )
          )
        end)

        assert {:error, {:consumer_failure, %{attempts: ^attempt}}} =
                 InteractionA0.ConsumerProgress.run("stats", article.id, fn ->
                   B.publish(:g4, article.id, 500,
                     before_commit: fn -> Bg.rollback(:transient_injection) end
                   )
                 end)

        state = InteractionA0.ConsumerProgress.state("stats", article.id)
        assert state.attempts == attempt and state.generation == attempt
        assert state.total_failures == attempt
        assert state.failed == (attempt == 3)
        assert stats(article.id) == nil and pending(article.id) == 1

        if attempt == 3 do
          assert {:ok, :skipped} =
                   InteractionA0.ConsumerProgress.run("stats", article.id, fn ->
                     flunk("Failed fence was ignored")
                   end)
        end

        state
      end

    record("transient-failures", %{progress: failures, pending: 1, publication_events: 0})
    assert {:ok, 4} = InteractionA0.ConsumerProgress.requeue("stats", article.id)

    assert {:ok, 1} =
             InteractionA0.ConsumerProgress.run("stats", article.id, fn ->
               B.publish(:g4, article.id)
             end)

    assert stats(article.id) == 1 and pending(article.id) == 0

    assert %{attempts: 0, total_failures: 3, failed: false} =
             InteractionA0.ConsumerProgress.state("stats", article.id)

    assert %{failure_count: 3, failed_targets: 0} =
             InteractionA0.ConsumerProgress.metrics([article.id])

    assert {:ok, _} = B.preview(article.id)

    record("transient-recovered", %{
      progress: InteractionA0.ConsumerProgress.state("stats", article.id),
      stats: 1,
      pending: 0,
      new_business_input: 0
    })
  end

  @tag a0_hundred_targets: true
  test "one permanent failure among exactly one hundred targets preserves ninety nine healthy targets under append" do
    {:ok, owner} = user()
    {:ok, actor} = user()
    {:ok, community} = mock_community(owner)

    [poison | ordinary] =
      for _ <- 1..100 do
        {_, article, _, _} = mock_article(:post, community, owner)
        binding = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)

        %{
          id: article.id,
          path: %{community: community.slug, thread: "POST", innerId: to_string(binding.inner_id)}
        }
      end
      |> Enum.sort_by(& &1.id)

    System.put_env("A0_POISON_STATS_TARGET", poison.id)
    assert :ok = Ecto.Migrator.up(Repo, @version, InteractionA0.PoisonStatsMigration, log: false)

    on_exit(fn ->
      Ecto.Migrator.down(Repo, @version, InteractionA0.PoisonStatsMigration, log: false)
      System.delete_env("A0_POISON_STATS_TARGET")
    end)

    for target <- [poison | ordinary], do: request(target.path, actor)
    for target <- [poison | ordinary], do: assert({:ok, 1} = B.dispatch(500, target.id))
    start_supervised!({InteractionA0.BackgroundScanner, group: :g4, poll_ms: 50})
    ordinary_ids = Enum.map(ordinary, & &1.id)

    await(fn ->
      Repo.aggregate(
        from(s in "a0_boundary_stats",
          where: s.article_id in type(^ordinary_ids, {:array, Ecto.UUID}) and s.count == 1
        ),
        :count
      ) == 99
    end)

    assert %{failed: true, attempts: 1, generation: 1, total_failures: 1} =
             InteractionA0.ConsumerProgress.state("stats", poison.id)

    appenders =
      for _ <- 1..5 do
        {:ok, extra} = user()
        request(poison.path, extra)
        assert {:ok, 1} = B.dispatch(500, poison.id)
        extra
      end

    request(hd(ordinary).path, hd(appenders))
    assert {:ok, 1} = B.dispatch(500, hd(ordinary).id)
    await(fn -> stats(hd(ordinary).id) == 2 end)

    assert %{failed: true, attempts: 1, generation: 1, total_failures: 1} =
             InteractionA0.ConsumerProgress.state("stats", poison.id)

    assert pending(poison.id) == 6 and stats(poison.id) == nil

    ids = [poison.id | ordinary_ids]
    assert %{failure_count: 1, failed_targets: 1} = InteractionA0.ConsumerProgress.metrics(ids)

    record("hundred-targets-before-requeue", %{
      targets: 100,
      ordinary_published: 99,
      ordinary_later_write_count: 2,
      append_after_failure: 5,
      failed_pending: 6,
      failed_progress: InteractionA0.ConsumerProgress.state("stats", poison.id),
      effective_graphql_changes: 106
    })

    assert :ok =
             Ecto.Migrator.down(Repo, @version, InteractionA0.PoisonStatsMigration, log: false)

    assert {:ok, 2} = InteractionA0.ConsumerProgress.requeue("stats", poison.id)
    await(fn -> stats(poison.id) == 6 and pending(poison.id) == 0 end)

    await(fn ->
      Repo.aggregate(
        from(p in "a0_boundary_previews",
          where: p.article_id in type(^ids, {:array, Ecto.UUID}) and p.requested > p.applied
        ),
        :count
      ) == 0
    end)

    stop_supervised!(InteractionA0.BackgroundScanner)
    assert %{failure_count: 1, failed_targets: 0} = InteractionA0.ConsumerProgress.metrics(ids)

    record("hundred-targets-recovered", %{
      targets: 100,
      ordinary_published: 99,
      recovered_stats: stats(poison.id),
      recovered_pending: pending(poison.id),
      final_progress: InteractionA0.ConsumerProgress.state("stats", poison.id),
      new_input_after_requeue: 0
    })
  end

  defp preview(target) do
    Repo.one(
      from(p in "a0_boundary_previews",
        where: p.article_id == type(^target, Ecto.UUID),
        select: map(p, [:requested, :applied, :revision, :members])
      )
    )
  end

  defp job(id), do: Repo.get!(Oban.Job, id, prefix: "a0_boundary_jobs")

  defp stats(target),
    do:
      Repo.one(
        from(s in "a0_boundary_stats",
          where: s.article_id == type(^target, Ecto.UUID),
          select: s.count
        )
      )

  defp pending(target),
    do:
      Repo.aggregate(
        from(t in "a0_boundary_todos",
          where: t.article_id == type(^target, Ecto.UUID) and t.done == false
        ),
        :count
      )

  defp record(suffix, data),
    do:
      File.write!(
        System.fetch_env!("A0_DOMAIN_FAILURE_REPORT") <> "." <> suffix <> ".json",
        Jason.encode!(data) <> "\n"
      )

  defp await(fun, deadline \\ System.monotonic_time(:millisecond) + 120_000) do
    unless fun.() do
      assert System.monotonic_time(:millisecond) < deadline, "permanent fault observation expired"
      Process.sleep(10)
      await(fun, deadline)
    end
  end

  defp request(path, actor) do
    doc = File.read!(Path.join(System.fetch_env!("SCENARIO_GRAPHQL_DIR"), "UpvotePost.graphql"))

    response =
      simu_conn(:user, actor)
      |> put_private(:a0_group, :g4)
      |> post("/graphql", %{
        query: doc,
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
      mock_attrs(:user, %{login: "p" <> String.slice(key, 0, 17), email: key <> "@example.test"})
    )
  end
end
