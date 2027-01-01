defmodule GroupherServer.CMS.Import.ReconciliationTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.EventHub
  alias EventHub.Model.Event
  alias CMS.Import.{Dispatch, FlowHelpers, Reconciliation}
  alias Ecto.Adapters.SQL.Sandbox
  alias CMS.Import.Model.Job
  alias CMS.Import.Model.Job.Attempt

  @cache :groupher_service_token_cache
  @key {"https://import.groupher.com/internal/import/dispatch", ["import:dispatch"]}

  setup context do
    if context[:committed_fixture] do
      Sandbox.unboxed_run(Repo, fn -> fixture(true) end)
    else
      fixture(false)
    end
  end

  defp fixture(committed?) do
    FlowHelpers.secret()
    previous_limits = Application.get_env(:groupher_server, :docs_import_execution)

    Application.put_env(:groupher_server, :docs_import_execution,
      analyze_seconds: 60,
      apply_seconds: 90
    )

    on_exit(fn ->
      if previous_limits do
        Application.put_env(:groupher_server, :docs_import_execution, previous_limits)
      else
        Application.delete_env(:groupher_server, :docs_import_execution)
      end
    end)

    {:ok, actor} = db_insert(:user)

    site =
      if committed? do
        site = FlowHelpers.committed_community(actor)

        on_exit(fn ->
          Sandbox.unboxed_run(Repo, fn ->
            assert {:ok, :ok} = FlowHelpers.delete_committed_fixture(site)
          end)
        end)

        site
      else
        {:ok, site} = db_insert(:community)
        site
      end

    simu_conn(:user, actor,
      passport: %{
        global: %{is_root: false, permissions: %{}},
        communities: %{site.slug => %{permissions: %{"doc.import" => true}}},
        community_permissions: %{}
      }
    )

    input = %{
      command_id: Ecto.UUID.generate(),
      source: %{platform: "github", repo: "acme/docs", branch: "main", content_root: "docs"}
    }

    {:ok, job} = CMS.start_doc_import(site, actor, input)
    row = Repo.get_by!(Job, hash_id: job.job_id)
    attempt = Repo.get_by!(Attempt, job_id: row.id)
    previous = Application.get_env(:groupher_server, Dispatch)
    tokens = :ets.lookup(@cache, @key)
    :ets.insert(@cache, {@key, "test-token", System.system_time(:second) + 600})

    Application.put_env(:groupher_server, Dispatch,
      origin: "https://import.example",
      plug: {Req.Test, __MODULE__}
    )

    on_exit(fn ->
      :ets.delete(@cache, @key)
      :ets.insert(@cache, tokens)

      if previous do
        Application.put_env(:groupher_server, Dispatch, previous)
      else
        Application.delete_env(:groupher_server, Dispatch)
      end
    end)

    %{actor: actor, site: site, job: job, row: row, attempt: attempt}
  end

  test "导入监听启用时独立队列仅登记一次对账任务" do
    registry = EventHub.registry!()
    options = [queues: [], plugins: [{Oban.Plugins.Cron, [crontab: []]}]]
    schedule = &GroupherServer.Jobs.EventHubWake.options(registry, &1)
    configured = options |> schedule.() |> schedule.()
    assert configured[:queues][:event_hub_isolated] == 1
    entries = configured[:plugins][Oban.Plugins.Cron][:crontab]

    assert Enum.count(
             entries,
             &(&1 == {"* * * * *", GroupherServer.Jobs.DocImportReconciliation})
           ) == 1

    refute Enum.any?(entries, fn {_, worker} -> worker == Reconciliation end)
  end

  test "其他服务即使持有相同范围也不能首次领取", ctx do
    assert {:error, %{reason: :import_service_principal_invalid}} =
             CMS.claim_doc_import(principal("service:other"), key(ctx))

    assert Repo.get!(Attempt, ctx.attempt.id).status == :pending
  end

  test "派发耗尽且未领取时只开放用户重试，不直接创建新尝试", ctx do
    event = Repo.get_by!(Event, operation_ref: ctx.job.job_id)

    Repo.update!(
      Ecto.Changeset.change(event,
        dispatch_status: :failed,
        last_error_code: "import_dispatch_unavailable",
        failure_generation: event.failure_generation + 1
      )
    )

    status(ctx, "unknown")

    assert {:ok, %{status: :failed, retryable: true, error_code: "import_dispatch_unavailable"}} =
             reconcile(ctx)

    assert [%Attempt{status: :failed}] = Repo.all_by(Attempt, job_id: ctx.row.id)
    assert [_] = Repo.all_by(Event, operation_ref: ctx.job.job_id)
    assert {:error, :import_attempt_stale} = CMS.claim_doc_import(principal(), key(ctx))
  end

  test "已领取的实例丢失终态回调，确认失败后才允许重试", ctx do
    assert {:ok, _} = CMS.claim_doc_import(principal(), key(ctx))
    status(ctx, "unknown")
    assert {:ok, %{status: :analyzing}} = reconcile(ctx)
    status(ctx, "errored")

    assert {:ok,
            %{status: :failed, retryable: true, error_code: "import_workflow_failed"} = failed} =
             reconcile(ctx)

    assert {:ok, %{status: :analyzing}} =
             CMS.retry_doc_import(
               ctx.site,
               ctx.job.job_id,
               ctx.actor,
               Ecto.UUID.generate(),
               failed.retry_generation
             )

    assert {:error, :import_attempt_stale} = CMS.claim_doc_import(principal(), key(ctx))
  end

  test "查询期间取消任务，旧结果不能覆盖取消", ctx do
    Req.Test.expect(__MODULE__, fn conn ->
      assert {:ok, _} = CMS.cancel_doc_import(ctx.site, ctx.job.job_id, ctx.actor)
      Req.Test.json(conn, %{instanceId: ctx.attempt.instance_id, status: "terminated"})
    end)

    assert {:error, :import_attempt_stale} = reconcile(ctx)
    assert Repo.get!(Job, ctx.row.id).status == :cancelled
  end

  test "查询期间重试，旧实例的终态不能写入新尝试", ctx do
    assert {:ok, _} = CMS.claim_doc_import(principal(), key(ctx))

    Req.Test.expect(__MODULE__, fn conn ->
      failure = Map.merge(key(ctx), %{error_code: "network", retryable: true})
      assert {:ok, failed} = CMS.fail_doc_import(principal(), failure)

      assert {:ok, _} =
               CMS.retry_doc_import(
                 ctx.site,
                 ctx.job.job_id,
                 ctx.actor,
                 Ecto.UUID.generate(),
                 failed.retry_generation
               )

      Req.Test.json(conn, %{instanceId: ctx.attempt.instance_id, status: "errored"})
    end)

    assert {:error, :import_attempt_stale} = reconcile(ctx)
    assert Repo.get!(Job, ctx.row.id).status == :analyzing
    assert Repo.get_by!(Attempt, job_id: ctx.row.id, attempt: 2).status == :pending
  end

  test "身份错配和服务不可用均不能推断失败", ctx do
    Req.Test.expect(__MODULE__, fn conn ->
      Req.Test.json(conn, %{instanceId: "other", status: "errored"})
    end)

    assert {:error, :import_dispatch_unavailable} = reconcile(ctx)
    Req.Test.expect(__MODULE__, fn conn -> Req.Test.transport_error(conn, :timeout) end)
    assert {:error, :import_dispatch_unavailable} = reconcile(ctx)
    assert Repo.get!(Job, ctx.row.id).status == :analyzing
  end

  test "重复领取不延长分析期限，完成后预览不受执行期限限制", ctx do
    started = DateTime.add(DateTime.utc_now(:second), -45)
    Repo.update!(Ecto.Changeset.change(ctx.attempt, inserted_at: started))
    assert {:ok, claim} = CMS.claim_doc_import(principal(), key(ctx))
    assert claim.expires_at == DateTime.add(started, 60)
    claimed = Repo.get!(Attempt, ctx.attempt.id)
    Repo.update!(Ecto.Changeset.change(claimed, updated_at: DateTime.add(started, 10)))
    assert {:ok, ^claim} = CMS.claim_doc_import(principal(), key(ctx))
    assert Repo.get!(Attempt, ctx.attempt.id).inserted_at == started

    receipt = FlowHelpers.receipt(key(ctx), FlowHelpers.dataset())
    assert {:ok, %{status: :reviewing}} = CMS.complete_doc_import(principal(), receipt)
    expire_attempt(ctx.attempt)
    assert {:ok, %{status: :reviewing}} = reconcile(ctx)
    assert Repo.get!(Attempt, ctx.attempt.id).status == :completed
  end

  for remote <- ["running", "unknown", "complete", :unavailable] do
    test "分析停滞 #{remote} 到期只开放手动重试，旧回调失效", ctx do
      assert {:ok, _} = CMS.claim_doc_import(principal(), key(ctx))
      receipt = FlowHelpers.receipt(key(ctx), FlowHelpers.dataset())

      Req.Test.stub(__MODULE__, fn conn ->
        case unquote(remote) do
          :unavailable -> Req.Test.transport_error(conn, :timeout)
          value -> Req.Test.json(conn, %{instanceId: ctx.attempt.instance_id, status: value})
        end
      end)

      case unquote(remote) do
        :unavailable -> assert {:error, :import_dispatch_unavailable} = reconcile(ctx)
        _ -> assert {:ok, %{status: :analyzing}} = reconcile(ctx)
      end

      expire_attempt(ctx.attempt)
      assert {:error, :import_attempt_stale} = CMS.complete_doc_import(principal(), receipt)
      assert {:error, :import_attempt_stale} = CMS.claim_doc_import(principal(), key(ctx))

      assert {:ok, %{status: :failed, retryable: true, error_code: "import_execution_timeout"}} =
               reconcile(ctx)

      assert {:ok, %{status: :failed} = failed} = reconcile(ctx)
      assert [%Attempt{status: :failed, attempt: 1}] = Repo.all_by(Attempt, job_id: ctx.row.id)
      assert {:error, :import_attempt_stale} = CMS.complete_doc_import(principal(), receipt)
      assert {:error, :import_attempt_stale} = CMS.claim_doc_import(principal(), key(ctx))

      assert {:ok, %{status: :analyzing}} =
               CMS.retry_doc_import(
                 ctx.site,
                 ctx.job.job_id,
                 ctx.actor,
                 Ecto.UUID.generate(),
                 failed.retry_generation
               )

      assert {:error, :import_attempt_stale} = CMS.complete_doc_import(principal(), receipt)

      assert {:ok, %{claimed: true}} =
               CMS.claim_doc_import(principal(), FlowHelpers.key(ctx.job, 2))
    end
  end

  test "任务有效期短于执行期限时，领取返回较早的截止时间", ctx do
    expires = DateTime.add(DateTime.utc_now(:second), 30)
    Repo.update!(Ecto.Changeset.change(ctx.row, expires_at: expires))
    assert {:ok, %{expires_at: ^expires}} = CMS.claim_doc_import(principal(), key(ctx))
  end

  test "重启后未领取的尝试缺失派发事件，仍按原始创建时间超时", ctx do
    Repo.delete!(Repo.get_by!(Event, operation_ref: ctx.job.job_id))
    expire_attempt(ctx.attempt)

    assert {:ok, %{status: :failed, error_code: "import_execution_timeout", retryable: true}} =
             reconcile(ctx)

    assert [%Attempt{status: :failed}] = Repo.all_by(Attempt, job_id: ctx.row.id)
  end

  test "首批 32 条全部撤权，下一分钟继续结算", ctx do
    {:ok, other} = db_insert(:user)

    simu_conn(:user, other,
      passport: %{
        global: %{is_root: false, permissions: %{}},
        communities: %{ctx.site.slug => %{permissions: %{"doc.import" => true}}},
        community_permissions: %{}
      }
    )

    assert {:ok, _} = CMS.Gate.access_check(other, :import_docs, ctx.site)
    # 选择分钟 0 同时整除 3 和 2。真实截止时间仍按当前 UTC 时间计算。
    selection = DateTime.from_unix!(0)
    started = DateTime.add(DateTime.utc_now(:second), -120)

    jobs =
      for index <- 1..65 do
        actor = if index <= 32, do: other, else: ctx.actor
        sweep_fixture(ctx, actor, started, started)
      end

    admin = Repo.get_by!(CMS.Model.CommunityAdmin, community_id: ctx.site.id, user_id: other.id)
    permissions = Map.delete(admin.permissions, "doc.import")
    Repo.update!(CMS.Model.CommunityAdmin.changeset(admin, %{permissions: permissions}))
    assert {:error, _} = CMS.Gate.access_check(other, :import_docs, ctx.site)

    {denied, allowed} = Enum.split(jobs, 32)
    {finished, [last]} = Enum.split(allowed, 32)

    # 65 条，3 页，分钟 0 选第 0 页。前 32 条全部撤权。
    assert {:ok, %{checked: 32, failed: 32}} = Reconciliation.sweep(selection)
    assert_sweep_state(jobs, [])

    # 65 条，3 页，分钟 1 选第 1 页。仅中间 32 条结算。
    assert {:ok, %{checked: 32, failed: 0}} = Reconciliation.sweep(DateTime.add(selection, 60))
    assert_sweep_state(jobs, finished)

    # 剩余 33 条，2 页，分钟 2 选第 0 页。撤权记录仍保留。
    assert {:ok, %{checked: 32, failed: 32}} = Reconciliation.sweep(DateTime.add(selection, 120))
    assert_sweep_state(jobs, finished)

    # 分钟 3 选第 1 页，最后一条结算，回绕前 31 条撤权记录。
    assert {:ok, %{checked: 32, failed: 31}} = Reconciliation.sweep(DateTime.add(selection, 180))
    assert_sweep_state(jobs, finished ++ [last])

    # 剩余 32 条仅为撤权任务，再扫一轮也不能写入。
    assert {:ok, %{checked: 32, failed: 32}} = Reconciliation.sweep(DateTime.add(selection, 240))
    assert_sweep_state(jobs, jobs -- denied)
  end

  test "到期与远端探测独立计数，每轮最多 32 加 10 条", ctx do
    now = DateTime.utc_now(:second)
    started = DateTime.add(now, -120)
    for _ <- 1..33, do: sweep_fixture(ctx, ctx.actor, started, started)

    shard = rem(div(DateTime.to_unix(now), 60), 5)
    cutoff = DateTime.add(now, -61)
    # 只让当前分片的 11 条进入远端探测窗口，缺失事件应各自失败。
    count =
      Enum.reduce_while(1..100, 0, fn _, count ->
        job = sweep_fixture(ctx, ctx.actor, now, cutoff)
        count = if rem(job.id, 5) == shard, do: count + 1, else: count
        if count == 11, do: {:halt, count}, else: {:cont, count}
      end)

    assert count == 11
    assert {:ok, %{checked: 42, failed: 10}} = Reconciliation.sweep(now)
  end

  defp assert_sweep_state(jobs, finished) do
    expected = MapSet.new(finished, & &1.id)

    for job <- jobs do
      current = Repo.get!(Job, job.id)
      attempt = Repo.get_by!(Attempt, job_id: job.id)

      if MapSet.member?(expected, job.id) do
        assert %Job{status: :failed, error_code: "import_execution_timeout"} = current
        assert attempt.status == :failed
      else
        assert current == job
        assert attempt.status == :pending
      end
    end
  end

  defp sweep_fixture(ctx, actor, started, updated) do
    job =
      Repo.insert!(%Job{
        actor_id: actor.id,
        community_id: ctx.site.id,
        connection_id: ctx.row.connection_id,
        source_info: ctx.row.source_info,
        command_id: Ecto.UUID.generate(),
        expires_at: ctx.row.expires_at,
        status: :analyzing
      })

    Repo.insert!(%Attempt{
      job_id: job.id,
      phase: "analyze",
      attempt: 1,
      command_id: job.command_id,
      instance_id: FlowHelpers.key(%{job_id: job.hash_id}).instance_id,
      inserted_at: started,
      updated_at: updated
    })

    job
  end

  test "任务过期优先于执行超时，禁止重试", ctx do
    assert {:ok, _} = CMS.claim_doc_import(principal(), key(ctx))
    expire_attempt(ctx.attempt)
    expires = DateTime.add(DateTime.utc_now(:second), -1)
    Repo.update!(Ecto.Changeset.change(ctx.row, expires_at: expires))
    assert {:ok, %{status: :expired, actions: []}} = reconcile(ctx)

    assert {:error, _} =
             CMS.retry_doc_import(
               ctx.site,
               ctx.job.job_id,
               ctx.actor,
               Ecto.UUID.generate(),
               String.duplicate("0", 64)
             )
  end

  @tag :committed_fixture
  test "双连接竞争时超时先持有任务锁，迟到完成不能覆盖终态", ctx do
    Sandbox.unboxed_run(Repo, fn ->
      assert {:ok, _} = CMS.claim_doc_import(principal(), key(ctx))
      receipt = FlowHelpers.receipt(key(ctx), FlowHelpers.dataset())
      expire_attempt(ctx.attempt)
      parent = self()

      assert {:ok, waiter} =
               Repo.transaction(fn ->
                 assert {:ok, %{status: :failed, error_code: "import_execution_timeout"}} =
                          reconcile(ctx)

                 waiter =
                   Task.async(fn ->
                     Sandbox.unboxed_run(Repo, fn ->
                       pid =
                         Repo.one!(
                           from(p in fragment("pg_backend_pid()"), select: fragment("?", p))
                         )

                       send(parent, {:completing, pid})
                       CMS.complete_doc_import(principal(), receipt)
                     end)
                   end)

                 assert_receive {:completing, pid}, 5_000
                 assert blocked?(pid)
                 waiter
               end)

      assert {:error, :import_attempt_stale} = Task.await(waiter, 10_000)

      assert %Job{status: :failed, error_code: "import_execution_timeout"} =
               Repo.get!(Job, ctx.row.id)

      assert [%Attempt{status: :failed}] = Repo.all_by(Attempt, job_id: ctx.row.id)
    end)
  end

  defp blocked?(pid) do
    Enum.any?(1..200, fn _ ->
      blocked =
        Repo.exists?(
          from(p in fragment("pg_blocking_pids(?::integer)", ^pid),
            where: fragment("pg_backend_pid() = ANY(?)", p)
          )
        )

      case blocked do
        true ->
          true

        false ->
          Process.sleep(10)
          false
      end
    end)
  end

  defp expire_attempt(attempt) do
    started = DateTime.add(DateTime.utc_now(:second), -61)
    Repo.update!(Ecto.Changeset.change(attempt, inserted_at: started))
  end

  defp status(ctx, value) do
    Req.Test.expect(__MODULE__, fn conn ->
      refute Repo.in_transaction?()
      assert conn.request_path == "/internal/import/status"
      assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer test-token"]
      assert {:ok, body, _} = Plug.Conn.read_body(conn)

      assert Jason.decode!(body) == %{
               "jobId" => ctx.job.job_id,
               "phase" => "analyze",
               "attempt" => 1
             }

      Req.Test.json(conn, %{instanceId: ctx.attempt.instance_id, status: value})
    end)
  end

  defp reconcile(ctx), do: Reconciliation.reconcile(ctx.site, ctx.job.job_id, ctx.actor)

  defp key(ctx) do
    %{job_id: ctx.job.job_id, phase: "analyze", attempt: 1, instance_id: ctx.attempt.instance_id}
  end

  defp principal(subject \\ "service:import") do
    {:ok, principal} =
      CMS.build_import_service_principal(%{
        audience: "phoenix:import-api",
        subject: subject,
        scopes: MapSet.new(["import:write"]),
        token_id: Ecto.UUID.generate()
      })

    principal
  end
end
