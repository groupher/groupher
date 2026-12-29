Code.require_file("../../../../../../scripts/experiments/interaction-a0/boundary.exs", __DIR__)
Code.require_file("../../../../../../scripts/experiments/interaction-a0/runtime.exs", __DIR__)
Code.require_file("../../../../../../scripts/experiments/interaction-a0/prior-state.exs", __DIR__)

Code.require_file(
  "../../../../../../scripts/experiments/interaction-a0/diagnostics/paths.exs",
  __DIR__
)

Code.require_file(
  "../../../../../../scripts/experiments/interaction-a0/diagnostics/capture.exs",
  __DIR__
)

Code.require_file(
  "../../../../../../scripts/experiments/interaction-a0/diagnostics/test-support.exs",
  __DIR__
)

defmodule InteractionA0.Diagnostics.LocksTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.{Article, ArticleBinding, ArticleUpvote, CommandReceipt, PostReactionInfo}
  alias GroupherServer.Accounts.Model.User
  alias InteractionA0.BackgroundRepo
  alias InteractionA0.Diagnostics.{Capture, TestSupport}
  @moduletag :performance
  @moduletag skip: System.get_env("TEST_REF_ISOLATED") != "1"
  @moduletag timeout: 180_000
  @group if(System.get_env("D12_GROUP") == "g0-sql", do: :g0, else: :g1)
  @variant if(@group == :g0, do: :original, else: :fact_fused)

  setup_all do
    {:ok, runtime} = InteractionA0.Runtime.prepare()
    on_exit(fn -> InteractionA0.Runtime.restore(runtime) end)
    settings = BackgroundRepo.all(from(s in "pg_settings",
      where: s.name in ["shared_preload_libraries", "track_io_timing", "default_transaction_isolation", "max_connections", "synchronous_commit", "jit", "plan_cache_mode"],
      select: %{name: s.name, setting: s.setting}))
    extensions = BackgroundRepo.all(from(e in "pg_extension", where: e.extname == "pg_stat_statements", select: e.extname))
    publish(%{case: "database_capabilities", group: @group, settings: settings,
      pg_stat_statements_installed: extensions != [], database: Repo.config()[:database]})
    :ok
  end

  for resource <- [:binding, :article_fk, :user_fk, :fact_unique, :receipt] do
    @tag resource: resource
    test "真实请求等待 #{resource} 的双连接证据", %{resource: resource} do
      f = TestSupport.fixture()
      # 活动字段已触达，避免User外键试验先阻塞在Context的活动更新。
      {first, metadata} = TestSupport.request(f, @variant, :add, group: @group)
      assert TestSupport.ok(first, :add)["reactionOutcome"] == "CHANGED"
      TestSupport.ok(TestSupport.request(f, @variant, :remove, group: @group), :remove)
      id = if resource == :receipt, do: metadata.command_id, else: Ecto.UUID.generate()
      parent = self()

      holder =
        Task.async(fn ->
          Process.put(:d12_diagnostic_role, "lock_fixture_holder")
          begin = System.monotonic_time()

          result =
            Repo.transaction(fn ->
              acquire(resource, f, id)

              backend =
                Repo.one(
                  from(a in "pg_stat_activity",
                    where: a.pid == fragment("pg_backend_pid()"),
                    select: a.pid
                  )
                )

              ready = System.monotonic_time()
              send(parent, {:held, self(), backend, begin, ready})

              receive do
                :release ->
                  release_fixture(resource, f)
                  {:ok, :released}
              after
                10_000 -> raise "holder release timed out"
              end
            end)

          %{result: inspect(result), finished: System.monotonic_time()}
        end)

      assert_receive {:held, holder_pid, holder_backend, begin, ready}, 5_000

      {record, trace} =
        Capture.capture("#{@group}/#{resource}", fn ->
          client =
            Task.async(fn ->
              TestSupport.request(f, @variant, :add, command_id: id, group: @group)
            end)

          Process.put(:d12_diagnostic_role, "observer")
          blocked = await_blocked(holder_backend, System.monotonic_time(:millisecond) + 2500)
          assert blocked.wait_event_type == "Lock"
          assert holder_backend in blocked.blockers
          observed = System.monotonic_time()

          locks =
            BackgroundRepo.all(
              from(l in "pg_locks",
                where: l.pid in ^[holder_backend, blocked.pid],
                select: map(l, [:pid, :locktype, :mode, :granted, :relation, :virtualtransaction])
              )
            )

          Process.delete(:d12_diagnostic_role)
          releasing = System.monotonic_time()
          send(holder_pid, :release)
          {body, request_meta} = Task.await(client, 15_000)
          held = Task.await(holder, 15_000)
          expected = if resource in [:receipt, :fact_unique], do: "UNCHANGED", else: "CHANGED"

          if resource == :binding do
            # 该语句已开始并等待，隐藏尚未提交；按现行语句快照先线性化。
            response = TestSupport.ok(body, :add)
            assert response["reactionOutcome"] == "CHANGED"
            assert response["interactionState"]["viewerHasUpvoted"]
            after_id = Ecto.UUID.generate()

            {after_hide, _} =
              TestSupport.request(f, @variant, :add, command_id: after_id, group: @group)

            assert after_hide["errors"] not in [nil, []]
            refute Repo.exists?(from(r in CommandReceipt, where: r.command_id == ^after_id))

            assert Repo.aggregate(
                     from(a in ArticleUpvote,
                       where: a.article_id == ^f.article.id and a.user_id == ^f.actor.id
                     ),
                     :count
                   ) == 1
          else
            response = TestSupport.ok(body, :add)

            assert response["reactionOutcome"] ==
                     if(resource == :receipt, do: "CHANGED", else: expected)

            assert response["interactionState"]["viewerHasUpvoted"] == (resource != :receipt)
          end

          %{
            resource: resource,
            group: @group,
            holder_backend: holder_backend,
            holder_pid: inspect(holder_pid),
            request: request_meta,
            blocked: blocked,
            locks: locks,
            transaction_begin_bound: begin,
            lock_acquired_by: ready,
            blocked_observed_at: observed,
            release_requested_at: releasing,
            holder_finished_at: held.finished,
            response: body,
            exact_lock_acquisition: nil,
            lock_hold_lower_native: releasing - ready,
            lock_hold_upper_native: held.finished - begin,
            scope: "人工锁夹具 + 真实GraphQL；pg_locks事务ID等待不是行锁模式的直接读数；binding按重叠语句快照，隐藏后的新请求必须拒绝"
          }
        end)

      publish(Map.put(record, :trace, trace))
    end
  end

  test "共享统计行被锁时同步路径是否仍能完成" do
    f = TestSupport.fixture()
    parent = self()

    holder =
      Task.async(fn ->
        Repo.transaction(fn ->
          Repo.one!(
            from(p in PostReactionInfo,
              where: p.article_id == ^f.article.id,
              select: p.article_id,
              lock: "FOR UPDATE"
            )
          )

          backend =
            Repo.one(
              from(a in "pg_stat_activity",
                where: a.pid == fragment("pg_backend_pid()"),
                select: a.pid
              )
            )

          send(parent, {:projection_held, self(), backend})

          receive do
            :release -> {:ok, :released}
          after
            10_000 -> raise "projection holder timeout"
          end
        end)
      end)

    assert_receive {:projection_held, holder_pid, backend}, 5_000
    client = Task.async(fn -> TestSupport.request(f, @variant, :add, group: @group) end)

    if @group == :g1 do
      body = Task.await(client, 5_000)
      assert TestSupport.ok(body, :add)["interactionState"]["viewerHasUpvoted"]
      send(holder_pid, :release)
      Task.await(holder)
      publish(%{group: @group, resource: "shared_stats", completed_before_release: true})
    else
      blocked = await_blocked(backend, System.monotonic_time(:millisecond) + 2500)
      send(holder_pid, :release)
      body = Task.await(client, 15_000)
      assert TestSupport.ok(body, :add)["reactionOutcome"] == "CHANGED"
      Task.await(holder)

      publish(%{
        group: @group,
        resource: "shared_stats",
        completed_before_release: false,
        blocked: blocked
      })
    end
  end

  defp acquire(:binding, f, _id) do
    Repo.one!(
      from(b in ArticleBinding,
        where: b.article_id == ^f.article.id and b.community_id == ^f.community.id,
        lock: "FOR UPDATE"
      )
    )
  end

  defp acquire(:article_fk, f, _id) do
    Repo.one!(from(a in Article, where: a.id == ^f.article.id, lock: "FOR UPDATE"))
  end

  defp acquire(:user_fk, f, _id) do
    Repo.one!(from(u in User, where: u.id == ^f.actor.id, lock: "FOR UPDATE"))
  end

  defp acquire(:receipt, _f, id) do
    Repo.one!(from(r in CommandReceipt, where: r.command_id == ^id, lock: "FOR UPDATE"))
  end

  defp acquire(:fact_unique, f, _id) do
    fact =
      Repo.insert!(%ArticleUpvote{article_id: f.article.id, user_id: f.actor.id, thread: :post})

    {:ok, _} = CMS.Interactions.Projection.add_post_upvote(f.article.id, f.actor.id)
    fact
  end

  defp release_fixture(:binding, f) do
    {:ok, _} = CMS.Articles.BindingTrashPersist.hide(f.article, f.community, f.owner)
  end

  defp release_fixture(_, _), do: {:ok, :unchanged}

  defp await_blocked(backend, deadline) do
    rows =
      BackgroundRepo.all(
        from(a in "pg_stat_activity",
          where: a.datname == fragment("current_database()") and a.wait_event_type == "Lock",
          select: %{
            pid: a.pid,
            wait_event: a.wait_event,
            wait_event_type: a.wait_event_type,
            blockers: fragment("pg_blocking_pids(?)", a.pid)
          }
        )
      )

    case Enum.find(rows, &(backend in &1.blockers)) do
      nil ->
        assert System.monotonic_time(:millisecond) < deadline,
               "no owned PostgreSQL lock waiter observed"

        Process.sleep(10)
        await_blocked(backend, deadline)

      row ->
        row
    end
  end

  defp publish(record) do
    File.write!(System.fetch_env!("D12_LOCK_REPORT"), Jason.encode!(record) <> "\n", [:append])
  end
end
