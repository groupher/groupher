Code.require_file("../../../../../scripts/experiments/interaction-a0/boundary.exs", __DIR__)
Code.require_file("../../../../../scripts/experiments/interaction-a0/runtime.exs", __DIR__)
Code.require_file("../../../../../scripts/experiments/interaction-a0/retirement.exs", __DIR__)

defmodule InteractionA0.RetirementTest do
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
  alias InteractionA0.ConsumerProgress, as: F
  alias InteractionA0.Retirement, as: GC
  @endpoint InteractionA0.Endpoint
  @moduletag :performance
  @moduletag skip:
               System.get_env("TEST_REF_ISOLATED") != "1" or
                 System.get_env("A0_RETIREMENT") != "1"
  @moduletag timeout: 60_000

  setup_all do
    target = Application.fetch_env!(:groupher_server, :managed_database_target)
    assert target[:database] == "groupher_groupher_d6af7f10_d6af7f107ce11860_test"
    {:ok, runtime} = InteractionA0.Runtime.prepare()
    on_exit(fn -> InteractionA0.Runtime.restore(runtime) end)
    :ok
  end

  test "pending and Failed sources survive cleanup until explicitly requeued and acknowledged" do
    {target, path, [first, second]} = fixture()
    request(path, first)
    assert {:ok, 1} = B.dispatch(500, target)
    assert {:ok, _} = F.run("preview", target, fn -> B.preview(target) end)

    assert {:error, {:consumer_failure, %{failed: true}}} =
             F.run("stats", target, fn ->
               B.publish(:g4, target, 500, before_commit: fn -> Bg.rollback(:deleted) end)
             end)

    request(path, second)
    assert {:ok, 1} = B.dispatch(500, target)
    {watermark, cutoff} = expire(target)
    before = GC.capture(target)
    assert {:error, :unresolved_consumer} = GC.retire(target, before, watermark, cutoff)
    assert counts(target) == %{sources: 2, todos: 2, pending: 2}
    assert %{failed: true, generation: 1} = F.state("stats", target)

    assert {:ok, 2} = F.requeue("stats", target)
    assert {:error, :stale_generation} = GC.retire(target, before, watermark, cutoff)
    assert {:ok, 2} = F.run("stats", target, fn -> B.publish(:g4, target) end)
    assert {:ok, _} = F.run("preview", target, fn -> B.preview(target) end)

    assert {:ok, %{source: 2, todos: 2}} =
             GC.retire(target, GC.capture(target), watermark, cutoff)

    assert counts(target) == %{sources: 0, todos: 0, pending: 0}
    assert stats(target) == 2
    record("failed-pending", %{before: before, after_recovery: GC.capture(target), retired: 2})
  end

  test "requeue advances generation before an old cleanup request can delete acknowledged sources" do
    {target, path, [first, _]} = fixture()
    request(path, first)
    settle(target)
    {watermark, cutoff} = expire(target)
    old = GC.capture(target)
    assert {:ok, 2} = F.requeue("stats", target)
    assert {:error, :stale_generation} = GC.retire(target, old, watermark, cutoff)
    assert counts(target) == %{sources: 1, todos: 1, pending: 0}

    assert {:ok, %{source: 1, todos: 1}} =
             GC.retire(target, GC.capture(target), watermark, cutoff)

    record("requeue-first", %{
      captured: old,
      current: GC.capture(target),
      stale_cleanup: "rejected"
    })
  end

  test "cleanup locks requeue while a new foreground Fact commits and survives the old watermark" do
    {target, path, [first, second]} = fixture()
    request(path, first)
    settle(target)
    {watermark, cutoff} = expire(target)
    captured = GC.capture(target)
    parent = self()

    cleanup =
      Task.async(fn ->
        GC.retire(target, captured, watermark, cutoff,
          locked: fn ->
            send(parent, {:cleanup_locked, self(), backend(Bg)})

            receive do
              :release -> :ok
            after
              10_000 -> raise "cleanup barrier expired"
            end
          end
        )
      end)

    assert_receive {:cleanup_locked, cleaner, cleaner_backend}, 5000

    requeue =
      Task.async(fn ->
        Bg.transaction(fn ->
          send(parent, {:requeue_started, backend(Bg)})
          F.requeue("stats", target)
        end)
      end)

    assert_receive {:requeue_started, requeue_backend}, 5000
    await(fn -> cleaner_backend in blockers(requeue_backend) end)
    {foreground_us, _} = :timer.tc(fn -> request(path, second) end)
    assert counts(target).sources == 2
    send(cleaner, :release)
    assert {:ok, %{source: 1, todos: 1}} = Task.await(cleanup, 5000)
    assert {:ok, {:ok, 2}} = Task.await(requeue, 5000)
    assert counts(target) == %{sources: 1, todos: 0, pending: 0}

    # 定向重投不重新创建已回收的旧来源；新来源仍由真实 dispatcher 正常接手。
    settle(target)
    assert stats(target) == 2
    assert counts(target) == %{sources: 1, todos: 1, pending: 0}
    assert {:error, :stale_generation} = F.record_failure("stats", target, 1, :late_old_error)

    record("cleanup-first", %{
      cleaner_backend: cleaner_backend,
      requeue_backend: requeue_backend,
      foreground_us: foreground_us,
      retained_new_source: 1,
      final_stats: 2,
      final_generation: GC.capture(target)
    })
  end

  defp settle(target) do
    assert {:ok, _} = B.dispatch(500, target)
    assert {:ok, _} = F.run("stats", target, fn -> B.publish(:g4, target) end)
    assert {:ok, _} = F.run("preview", target, fn -> B.preview(target) end)
  end

  defp expire(target) do
    # 仅推进测试恢复窗口，不批量制造历史事件，也不依赖真实等待。
    cutoff = DateTime.add(DateTime.utc_now(), -60, :second)
    source = from(e in "a0_boundary_events", where: e.article_id == type(^target, Ecto.UUID))
    Bg.update_all(source, set: [occurred_at: DateTime.add(cutoff, -1, :second)])
    {Bg.one!(from(e in source, select: max(e.id))), cutoff}
  end

  defp counts(target) do
    source = from(e in "a0_boundary_events", where: e.article_id == type(^target, Ecto.UUID))
    todo = from(t in "a0_boundary_todos", where: t.article_id == type(^target, Ecto.UUID))

    %{
      sources: Repo.aggregate(source, :count),
      todos: Repo.aggregate(todo, :count),
      pending: Repo.aggregate(from(t in todo, where: t.done == false), :count)
    }
  end

  defp stats(target) do
    Repo.one(
      from(s in "a0_boundary_stats",
        where: s.article_id == type(^target, Ecto.UUID),
        select: s.count
      )
    )
  end

  defp backend(repo) do
    repo.one!(
      from(a in "pg_stat_activity", where: a.pid == fragment("pg_backend_pid()"), select: a.pid)
    )
  end

  defp blockers(pid) do
    Repo.one!(
      from(a in "pg_stat_activity",
        where: a.pid == ^pid,
        select: fragment("pg_blocking_pids(?)", a.pid)
      )
    )
  end

  defp await(fun, deadline \\ System.monotonic_time(:millisecond) + 5000) do
    unless fun.() do
      assert System.monotonic_time(:millisecond) < deadline
      Process.sleep(10)
      await(fun, deadline)
    end
  end

  defp record(suffix, data) do
    File.write!(
      System.fetch_env!("A0_RETIREMENT_REPORT") <> "." <> suffix <> ".json",
      Jason.encode!(data) <> "\n"
    )
  end

  defp fixture do
    [owner, first, second] =
      for _ <- 1..3 do
        key = Ecto.UUID.generate() |> String.replace("-", "")

        {:ok, user} =
          db_insert(
            :user,
            mock_attrs(:user, %{
              login: "gc" <> String.slice(key, 0, 16),
              email: key <> "@example.test"
            })
          )

        user
      end

    {:ok, community} = mock_community(owner)
    {_, article, _, _} = mock_article(:post, community, owner)
    binding = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)

    {article.id,
     %{community: community.slug, thread: "POST", innerId: to_string(binding.inner_id)},
     [first, second]}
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
end
