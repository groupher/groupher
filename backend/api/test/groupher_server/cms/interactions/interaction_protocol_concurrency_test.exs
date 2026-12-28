defmodule GroupherServer.Test.CMS.Interactions.InteractionProtocolConcurrencyTest do
  use ExUnit.Case, async: false

  import Ecto.Query
  import GroupherServer.Support.Factory

  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{CMS, EventHub, Repo}
  alias CMS.Interactions.Model.{ConsumerProgress, ConsumerTodo, InteractionEvent}
  alias CMS.Outbox.{InteractionDispatcher, InteractionQueue}

  @moduletag skip: System.get_env("TEST_REF_ISOLATED") != "1"
  @moduletag timeout: 60_000

  setup do
    scopes = Application.get_env(:groupher_server, :event_hub_live_scopes, [])

    on_exit(fn ->
      Application.put_env(:groupher_server, :event_hub_live_scopes, scopes)
      EventHub.install_registry!()
    end)

    Application.put_env(:groupher_server, :event_hub_live_scopes, [:interaction])
    EventHub.install_registry!()
    :ok
  end

  test "两席独立连接池运行交接，归还原调用方连接上下文" do
    config = Repo.config()
    assert config[:database] == System.fetch_env!("E7_EXPECTED")
    assert config[:hostname] == "localhost" and config[:port] == 5432
    assert config[:pool_size] == 20

    start_supervised!(
      Supervisor.child_spec(
        {Repo,
         name: GroupherServer.InteractionRepo,
         pool: DBConnection.ConnectionPool,
         pool_size: 2,
         telemetry_prefix: [:groupher_server, :interaction_repo]},
        id: GroupherServer.InteractionRepo
      )
    )

    Sandbox.unboxed_run(Repo, fn ->
      {site, article, _, actor} = mock_article(:post)
      cleanup(site)
      changes(article, actor, 2)
      previous = Repo.put_dynamic_repo(GroupherServer.InteractionRepo)

      try do
        assert Repo.get_dynamic_repo() == GroupherServer.InteractionRepo
        assert {:ok, 2} = InteractionDispatcher.dispatch()
        verify(article, 2)
      after
        Repo.put_dynamic_repo(previous)
      end

      assert Repo.get_dynamic_repo() == previous
    end)
  end

  test "隔离路径的两个 Dispatcher 各自获得完整唯一交接" do
    Sandbox.unboxed_run(Repo, fn ->
      {community, article, _, actor} = mock_article(:post)
      cleanup(community)
      changes(article, actor, 10)

      tasks =
        for _ <- 1..2 do
          connection(fn ->
            receive do
              :start -> InteractionDispatcher.dispatch()
            end
          end)
        end

      Enum.each(tasks, &send(&1.pid, :start))

      counts =
        Enum.map(tasks, fn t ->
          {:ok, count} = Task.await(t, 10_000)
          count
        end)

      assert Enum.sum(counts) == 10
      assert {:ok, 0} = InteractionDispatcher.dispatch()
      verify(article, 10)
    end)
  end

  test "较早事实延后提交，较晚提交者先交接，原操作不丢失" do
    Sandbox.unboxed_run(Repo, fn ->
      {site, first, _, actor} = mock_article(:post)
      {other_site, second, _, other} = mock_article(:post)
      cleanup(site)
      cleanup(other_site)
      parent = self()

      task =
        connection(fn ->
          Repo.transact_result(fn ->
            changes(first, actor, 1)
            send(parent, :written)

            receive do
              :commit -> {:ok, :committed}
            after
              10_000 -> {:error, :timeout}
            end
          end)
        end)

      assert_receive :written, 5000
      changes(second, other, 1)
      assert {:ok, 1} = InteractionDispatcher.dispatch()
      assert %{wakeup_pending: false} = Repo.get_by!(InteractionEvent, article_ref: second.id)
      refute Repo.get_by(InteractionEvent, article_ref: first.id)
      send(task.pid, :commit)
      assert {:ok, :committed} = Task.await(task)
      assert {:ok, 1} = InteractionDispatcher.dispatch()

      for source <- [first, second] do
        assert %{wakeup_pending: false} = Repo.get_by!(InteractionEvent, article_ref: source.id)

        assert Repo.aggregate(from(t in ConsumerTodo, where: t.target_ref == ^source.id), :count) ==
                 5
      end
    end)
  end

  test "跳过被锁的早到来源，先交撤销再交新增，最终统计按事实为零" do
    Sandbox.unboxed_run(Repo, fn ->
      {community, article, _, actor} = mock_article(:post)
      cleanup(community)
      changes(article, actor, 2)
      parent = self()

      task =
        connection(fn ->
          Repo.transact_result(fn ->
            event =
              Repo.one!(
                from(e in InteractionEvent,
                  where: e.article_ref == ^article.id and e.action == :add,
                  lock: "FOR UPDATE"
                )
              )

            send(parent, {:locked, event.id})

            receive do
              :release -> {:ok, :released}
            after
              10_000 -> {:error, :timeout}
            end
          end)
        end)

      assert_receive {:locked, id}, 5000
      assert {:ok, 1} = InteractionDispatcher.dispatch()
      assert %{wakeup_pending: true} = Repo.get!(InteractionEvent, id)

      assert %{wakeup_pending: false} =
               Repo.get_by!(InteractionEvent, article_ref: article.id, action: :remove)

      send(task.pid, :release)
      assert {:ok, :released} = Task.await(task)
      assert {:ok, 1} = InteractionDispatcher.dispatch()
      verify(article, 2)
      assert {:ok, _} = CMS.Interactions.Projection.AsyncStats.run()
      assert %{upvotes_count: 0} = CMS.Interactions.public_state(article)
    end)
  end

  test "同一热点多条有效变化与冷目标各获得一份统计席位" do
    Sandbox.unboxed_run(Repo, fn ->
      {hot_site, hot, _, actor} = mock_article(:post)
      {cold_site, cold, _, other} = mock_article(:post)
      cleanup(hot_site)
      cleanup(cold_site)
      changes(hot, actor, 10)
      changes(cold, other, 1)
      assert {:ok, 11} = InteractionDispatcher.dispatch()
      refs = [hot.id, cold.id]
      role = "e7_" <> Ecto.UUID.generate()

      Repo.update_all(
        from(t in ConsumerTodo, where: t.consumer == "stats" and t.target_ref in ^refs),
        set: [consumer: role]
      )

      Repo.update_all(
        from(p in ConsumerProgress, where: p.consumer == "stats" and p.target_ref in ^refs),
        set: [consumer: role]
      )

      # 同秒写入按进度 ID 排序。固定冷热年龄差，测试最老优先而非 UUID 顺序。
      Repo.update_all(
        from(p in ConsumerProgress, where: p.consumer == ^role and p.target_ref == ^hot.id),
        set: [oldest_pending_at: DateTime.add(DateTime.utc_now(:second), -60, :second)]
      )

      assert {:ok, targets} = InteractionQueue.targets(role, 2)
      assert Enum.sort(Enum.map(targets, & &1.target_ref)) == Enum.sort(refs)
      assert {:ok, [oldest]} = InteractionQueue.targets(role, 1)
      assert oldest.target_ref == hot.id
    end)
  end

  defp changes(article, actor, n) do
    for i <- 1..n do
      action =
        if rem(i, 2) == 1, do: &CMS.Interactions.upvote/3, else: &CMS.Interactions.undo_upvote/3

      assert {:ok, %{reaction_outcome: :changed}} = action.(article, actor, Ecto.UUID.generate())
    end
  end

  defp verify(article, n) do
    events =
      Repo.all(
        from(e in InteractionEvent,
          where: e.article_ref == ^article.id and not e.wakeup_pending,
          select: {e.id, e.action}
        )
      )

    assert length(events) == n

    expected =
      Enum.flat_map(events, fn {id, action} ->
        consumers = ~w(analysis notification stats ticket)
        consumers = if action == :add, do: ["achievement" | consumers], else: consumers
        Enum.map(consumers, &{id, &1})
      end)

    todos =
      Repo.all(
        from(t in ConsumerTodo,
          where: t.target_ref == ^article.id,
          select: {t.event_id, t.consumer}
        )
      )

    assert Enum.sort(todos) == Enum.sort(expected)

    assert %{requested: requested} =
             Repo.get_by!(ConsumerProgress, consumer: "stats", target_ref: article.id)

    assert requested in 1..2
  end

  defp connection(fun) do
    Task.async(fn -> Sandbox.unboxed_run(Repo, fn -> Repo.checkout(fun) end) end)
  end

  defp cleanup(community) do
    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        assert {:ok, :ok} = CMS.Seeds.FullCommunity.delete(community.slug)
      end)
    end)
  end
end
