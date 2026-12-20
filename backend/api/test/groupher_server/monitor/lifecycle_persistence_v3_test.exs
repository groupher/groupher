defmodule GroupherServer.Test.Monitor.LifecyclePersistenceV3Test do
  use GroupherServer.TestMate, async: false
  import Ecto.Query
  alias GroupherServer.{Auth, Monitor, Passport}
  alias Auth.Actor
  alias Monitor.Findings.{Attempt, Workflow, Window}
  alias Monitor.Findings.Model.{Finding, DetectorState}
  @policy %{step_seconds: 300, trigger_windows: 1, recovery_windows: 1, cooldown_seconds: 60}

  defp window(second, revision \\ 0) do
    stop = DateTime.add(~U[2026-12-18 10:00:00Z], second)

    {:ok, window} =
      Window.new(:global, %{
        from: DateTime.add(stop, -300),
        until: stop,
        ingested_before: DateTime.add(stop, revision)
      })

    window
  end

  defp group(outcome, reference \\ nil) do
    at = ~U[2026-12-18 09:59:00Z]

    candidate =
      if reference do
        %{
          source: "logs",
          component: "command",
          reason: "pending",
          title: "待确认命令",
          occurrences: 1,
          metrics: %{"commands" => 1},
          evidence_refs: [reference],
          first_seen_at: at,
          last_seen_at: at
        }
      end

    %{
      source: "logs",
      component: "command",
      reason: "pending",
      outcome: outcome,
      sample_count: 100,
      candidate: candidate
    }
  end

  defp result(groups) do
    %{
      groups: groups,
      policy: @policy,
      validity: if(Enum.any?(groups, &(&1.sample_count > 0)), do: :valid, else: :insufficient),
      sample_count: Enum.sum(Enum.map(groups, & &1.sample_count))
    }
  end

  test "首次恢复后修订命中、样本不足和消失都从完整进入窗口基线重算" do
    detector = "revision-" <> Ecto.UUID.generate()
    original = Ecto.UUID.generate()
    revised = Ecto.UUID.generate()
    assert {:ok, _} = Workflow.publish(window(0), detector, 1, result([group(:hit, original)]))
    finding = Repo.get_by!(Finding, detector: detector)
    assert {:ok, _} = Workflow.publish(window(300), detector, 1, result([group(:recovered)]))
    refute Repo.get!(Finding, finding.finding_id).active

    assert {:ok, _} =
             Workflow.publish(window(300, 1), detector, 1, result([group(:hit, revised)]))

    assert Repo.get!(Finding, finding.finding_id).active
    assert Repo.get!(Finding, finding.finding_id).evidence_refs == [revised]

    assert {:ok, _} =
             Workflow.publish(window(300, 2), detector, 1, result([group(:insufficient)]))

    current = Repo.get!(Finding, finding.finding_id)
    assert current.active
    assert current.evidence_refs == [original]
    assert current.evaluation_status == "insufficient"
    assert {:ok, _} = Workflow.publish(window(300, 3), detector, 1, result([]))
    assert Repo.get!(Finding, finding.finding_id).active
    assert Repo.aggregate(from(f in Finding, where: f.detector == ^detector), :count) == 1
  end

  test "窗口首次新增问题的修订撤销命中，不遗留本窗口活跃贡献" do
    detector = "revision-new-" <> Ecto.UUID.generate()

    assert {:ok, _} =
             Workflow.publish(window(0), detector, 1, result([group(:hit, Ecto.UUID.generate())]))

    assert {:ok, _} = Workflow.publish(window(0, 1), detector, 1, result([]))

    assert %{active: false, evaluation_status: "insufficient", last_confirmed_at: nil} =
             Repo.get_by!(Finding, detector: detector)
  end

  test "规则版本变化重新累计连续窗口，不重复贡献旧版本" do
    detector = "version-" <> Ecto.UUID.generate()
    policy = %{step_seconds: 300, trigger_windows: 2, recovery_windows: 2, cooldown_seconds: 60}
    g = group(:hit, Ecto.UUID.generate())
    payload = %{groups: [g], policy: policy, validity: :valid, sample_count: g.sample_count}
    assert {:ok, %{findings: 0}} = Workflow.publish(window(0), detector, 1, payload)
    assert {:ok, %{findings: 0}} = Workflow.publish(window(0, 1), detector, 2, payload)
    assert Repo.aggregate(from(f in Finding, where: f.detector == ^detector), :count) == 0
    assert {:ok, %{findings: 1}} = Workflow.publish(window(300), detector, 2, payload)
    assert Repo.get_by!(Finding, detector: detector).active
    assert {:ok, %{result: :stale}} = Workflow.publish(window(600), detector, 1, payload)
  end

  test "发布事务回滚不损伤上次证据，失败尝试独立记录并可重试" do
    detector = "rollback-" <> Ecto.UUID.generate()
    reference = Ecto.UUID.generate()
    assert {:ok, _} = Workflow.publish(window(0), detector, 1, result([group(:hit, reference)]))
    assert {:ok, attempt} = Attempt.begin(window(300), detector, 1)
    invalid = group(:hit, Ecto.UUID.generate())
    invalid = %{invalid | candidate: %{invalid.candidate | reason: nil}}

    assert {:error, :finding_write_unavailable} =
             Workflow.publish(window(300), detector, 1, result([invalid]), attempt)

    assert Repo.get_by!(Finding, detector: detector).evidence_refs == [reference]

    assert %{attempt_status: "failed", completed_until: stop} =
             Repo.get!(DetectorState, attempt.id)

    assert stop == window(0).until
    assert {:ok, retry} = Attempt.begin(window(300), detector, 1)
    refute retry.attempt_id == attempt.attempt_id

    assert {:ok, _} =
             Workflow.publish(window(300), detector, 1, result([group(:recovered)]), retry)
  end

  test "人工Resolved与Ignored遇到不足或失败保留活跃证据，明确恢复不改人工记录" do
    {:ok, manager} = db_insert(:user)

    %Passport.Model.GlobalPassport{}
    |> Passport.Model.GlobalPassport.changeset(%{
      user_id: manager.id,
      is_root: false,
      permissions: %{"mcp.insights.read" => true, "mcp.insights.manage" => true}
    })
    |> Repo.insert!()

    for {action, status} <- [{:resolve, "resolved"}, {:ignore, "ignored"}] do
      detector = "manual-" <> Ecto.UUID.generate()
      reference = Ecto.UUID.generate()
      g = group(:hit, reference)

      g = %{
        g
        | source: "mcp",
          component: "community_analysis_pages",
          candidate: %{g.candidate | source: "mcp", component: "community_analysis_pages"}
      }

      assert {:ok, _} = Workflow.publish(window(0), detector, 1, result([g]))
      finding = Repo.get_by!(Finding, detector: detector)

      assert {:ok, decided} =
               Workflow.decide(:global, finding.finding_id, %Actor{user: manager}, action, %{
                 release: "r-fixed",
                 expected_version: 0
               })

      assert decided.status == status
      insufficient = %{g | outcome: :insufficient, candidate: nil, sample_count: 0}
      assert {:ok, _} = Workflow.publish(window(300), detector, 1, result([insufficient]))
      current = Repo.get!(Finding, finding.finding_id)
      assert current.active
      assert current.status == status
      assert current.status_version == 1
      assert current.evidence_refs == [reference]
      assert {:ok, attempt} = Attempt.begin(window(600), detector, 1)
      assert {:ok, _} = Attempt.fail(attempt, "query_failed")
      assert Repo.get!(Finding, finding.finding_id).active

      assert {:ok, _} =
               Workflow.publish(
                 window(600),
                 detector,
                 1,
                 result([%{insufficient | outcome: :recovered, sample_count: 100}])
               )

      current = Repo.get!(Finding, finding.finding_id)
      refute current.active
      assert current.status == status
      assert current.status_version == 1
      assert current.evidence_refs == [reference]
    end
  end

  test "真实独立连接交错，新窗口先发布后旧任务失败不覆盖成功" do
    Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
      detector = "concurrent-" <> Ecto.UUID.generate()
      parent = self()

      older =
        Task.async(fn ->
          Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
            {:ok, attempt} = Attempt.begin(window(0), detector, 1)
            send(parent, {:registered, self()})

            receive do
              :fail -> Attempt.fail(attempt, "query_failed")
            end
          end)
        end)

      try do
        assert_receive {:registered, old_pid}, 5000

        newer =
          Task.async(fn ->
            Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
              {:ok, attempt} = Attempt.begin(window(300), detector, 1)
              Workflow.publish(window(300), detector, 1, result([]), attempt)
            end)
          end)

        assert {:ok, %{result: :applied}} = Task.await(newer)
        send(old_pid, :fail)
        assert {:ok, :recorded} = Task.await(older)
        state = Repo.get_by!(DetectorState, detector: detector)
        assert state.attempt_status == "succeeded"
        assert state.completed_until == window(300).until
      after
        if Process.alive?(older.pid), do: Task.shutdown(older, :brutal_kill)
        Repo.delete_all(from(f in Finding, where: f.detector == ^detector))
        Repo.delete_all(from(s in DetectorState, where: s.detector == ^detector))
      end
    end)
  end

  test "真实两连接同修订身份替换，旧计算晚发布不重复消费窗口" do
    Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
      detector = "same-revision-" <> Ecto.UUID.generate()
      owner = self()

      older =
        Task.async(fn ->
          Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
            {:ok, attempt} = Attempt.begin(window(0), detector, 1)
            send(owner, {:ready, self()})

            receive do
              :publish ->
                Workflow.publish(
                  window(0),
                  detector,
                  1,
                  result([group(:hit, Ecto.UUID.generate())]),
                  attempt
                )
            end
          end)
        end)

      try do
        assert_receive {:ready, pid}, 5000

        newer =
          Task.async(fn ->
            Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
              {:ok, attempt} = Attempt.begin(window(0), detector, 1)

              Workflow.publish(
                window(0),
                detector,
                1,
                result([group(:hit, Ecto.UUID.generate())]),
                attempt
              )
            end)
          end)

        assert {:ok, %{result: :applied}} = Task.await(newer)
        send(pid, :publish)
        assert {:ok, %{result: :stale}} = Task.await(older)
        state = Repo.get_by!(DetectorState, detector: detector)
        assert state.attempt_sequence == 2
        assert state.attempt_status == "succeeded"
        assert Repo.aggregate(from(f in Finding, where: f.detector == ^detector), :count) == 1
        [ledger] = Map.values(state.group_state)
        assert ledger["hits"] == 1
      after
        if Process.alive?(older.pid), do: Task.shutdown(older, :brutal_kill)
        Repo.delete_all(from(f in Finding, where: f.detector == ^detector))
        Repo.delete_all(from(s in DetectorState, where: s.detector == ^detector))
      end
    end)
  end

  test "发布等锁跨过deadline后按锁内当前时间拒绝，不改变旧成功与发现" do
    Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
      detector = "lock-expiry-" <> Ecto.UUID.generate()

      assert {:ok, _} =
               Workflow.publish(
                 window(0),
                 detector,
                 1,
                 result([group(:hit, Ecto.UUID.generate())])
               )

      finding = Repo.get_by!(Finding, detector: detector)
      {:ok, attempt} = Attempt.begin(window(300), detector, 1)
      owner = self()
      ref = make_ref()

      publisher =
        Task.async(fn ->
          Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
            pid =
              Repo.one!(
                from(s in DetectorState,
                  where: s.id == ^attempt.id,
                  select: fragment("pg_backend_pid()")
                )
              )

            Process.put({Repo, :scenario_query_observer}, fn operation, query ->
              if operation == :all and
                   match?(%Ecto.Query{from: %{source: {"detector_states", _}}}, query) do
                send(owner, {ref, :locking, DateTime.utc_now(:second)})
              end
            end)

            send(owner, {ref, :ready, pid})

            try do
              receive do
                :publish ->
                  Workflow.publish(
                    window(300),
                    detector,
                    1,
                    result([group(:hit, Ecto.UUID.generate())]),
                    attempt
                  )
              end
            after
              Process.delete({Repo, :scenario_query_observer})
            end
          end)
        end)

      try do
        assert_receive {^ref, :ready, publisher_pid}, 5000

        {:ok, :held_until_expired} =
          Repo.transaction(fn ->
            locked =
              Repo.one!(from(s in DetectorState, where: s.id == ^attempt.id, lock: "FOR UPDATE"))

            holder_pid =
              Repo.one!(
                from(s in DetectorState,
                  where: s.id == ^attempt.id,
                  select: fragment("pg_backend_pid()")
                )
              )

            send(publisher.pid, :publish)
            assert_receive {^ref, :locking, lock_started}, 5000

            wait_until(fn ->
              blocked =
                Repo.one!(
                  from(s in DetectorState,
                    where: s.id == ^attempt.id,
                    select: fragment("? = ANY(pg_blocking_pids(?))", ^holder_pid, ^publisher_pid)
                  )
                )

              blocked
            end)

            # :utc_datetime精度为秒；跨真实秒边界使旧锁前now严格早于已过期期限。
            wait_until(fn -> DateTime.after?(DateTime.utc_now(:second), lock_started) end)
            deadline = DateTime.utc_now(:second)
            assert DateTime.before?(lock_started, deadline)
            locked |> Ecto.Changeset.change(attempt_deadline: deadline) |> Repo.update!()
            :held_until_expired
          end)

        assert {:error, :detector_attempt_expired} = Task.await(publisher)
        current = Repo.get!(DetectorState, attempt.id)
        assert current.attempt_status == "expired"
        assert current.completed_until == window(0).until
        assert current.completed_ingested_before == window(0).ingested_before
        assert current.succeeded_at == attempt.succeeded_at
        assert current.group_state == attempt.group_state
        assert Repo.get!(Finding, finding.finding_id) == finding
      after
        if Process.alive?(publisher.pid), do: Task.shutdown(publisher, :brutal_kill)
        Repo.delete_all(from(f in Finding, where: f.detector == ^detector))
        Repo.delete_all(from(s in DetectorState, where: s.detector == ^detector))
      end
    end)
  end

  test "取得state锁后等待Finding锁超期，整笔发布回滚" do
    Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
      detector = "finding-lock-expiry-" <> Ecto.UUID.generate()

      assert {:ok, _} =
               Workflow.publish(
                 window(0),
                 detector,
                 1,
                 result([group(:hit, Ecto.UUID.generate())])
               )

      finding = Repo.get_by!(Finding, detector: detector)
      {:ok, attempt} = Attempt.begin(window(300), detector, 1)
      deadline = DateTime.add(DateTime.utc_now(:second), 2)
      attempt = attempt |> Ecto.Changeset.change(attempt_deadline: deadline) |> Repo.update!()
      owner = self()
      ref = make_ref()

      publisher =
        Task.async(fn ->
          Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
            pid =
              Repo.one!(
                from(s in DetectorState,
                  where: s.id == ^attempt.id,
                  select: fragment("pg_backend_pid()")
                )
              )

            Process.put({Repo, :scenario_query_observer}, fn operation, query ->
              if operation == :all and
                   match?(%Ecto.Query{from: %{source: {"findings", _}}}, query) do
                send(owner, {ref, :finding_lock, DateTime.utc_now(:second)})
              end
            end)

            send(owner, {ref, :ready, pid})

            try do
              receive do
                :publish ->
                  Workflow.publish(window(300), detector, 1, result([group(:recovered)]), attempt)
              end
            after
              Process.delete({Repo, :scenario_query_observer})
            end
          end)
        end)

      try do
        assert_receive {^ref, :ready, publisher_pid}, 5000

        {:ok, :released} =
          Repo.transaction(fn ->
            Repo.one!(
              from(f in Finding, where: f.finding_id == ^finding.finding_id, lock: "FOR UPDATE")
            )

            holder_pid =
              Repo.one!(
                from(f in Finding,
                  where: f.finding_id == ^finding.finding_id,
                  select: fragment("pg_backend_pid()")
                )
              )

            send(publisher.pid, :publish)
            assert_receive {^ref, :finding_lock, lock_started}, 5000
            assert DateTime.before?(lock_started, deadline)

            wait_until(fn ->
              Repo.one!(
                from(s in DetectorState,
                  where: s.id == ^attempt.id,
                  select:
                    fragment("?::integer = ANY(pg_blocking_pids(?))", ^holder_pid, ^publisher_pid)
                )
              )
            end)

            wait_until(fn -> not DateTime.before?(DateTime.utc_now(:second), deadline) end)
            :released
          end)

        assert {:error, :detector_attempt_expired} = Task.await(publisher)
        current = Repo.get!(DetectorState, attempt.id)
        assert current.attempt_status == "expired"
        assert current.completed_until == window(0).until
        assert current.group_state == attempt.group_state
        assert Repo.get!(Finding, finding.finding_id) == finding
      after
        if Process.alive?(publisher.pid), do: Task.shutdown(publisher, :brutal_kill)
        Repo.delete_all(from(f in Finding, where: f.detector == ^detector))
        Repo.delete_all(from(s in DetectorState, where: s.detector == ^detector))
      end
    end)
  end

  test "发布写入之后跨过deadline，最终成功推进拒绝并回滚全部Finding写入" do
    detector = "final-expiry-" <> Ecto.UUID.generate()

    assert {:ok, _} =
             Workflow.publish(window(0), detector, 1, result([group(:hit, Ecto.UUID.generate())]))

    finding = Repo.get_by!(Finding, detector: detector)
    {:ok, attempt} = Attempt.begin(window(300), detector, 1)
    deadline = DateTime.add(DateTime.utc_now(:second), 2)
    attempt = attempt |> Ecto.Changeset.change(attempt_deadline: deadline) |> Repo.update!()
    id = "publish-expiry-" <> Ecto.UUID.generate()
    owner = self()

    :ok =
      :telemetry.attach(
        id,
        [:groupher_server, :repo, :query],
        fn _, _, metadata, _ ->
          if self() == owner and metadata[:source] == "findings" and
               String.starts_with?(metadata.query, "UPDATE") do
            wait_until(fn -> not DateTime.before?(DateTime.utc_now(:second), deadline) end)
          end
        end,
        nil
      )

    try do
      assert {:error, :detector_attempt_expired} =
               Workflow.publish(window(300), detector, 1, result([group(:recovered)]), attempt)

      current = Repo.get!(DetectorState, attempt.id)
      assert current.attempt_status == "expired"
      assert current.completed_until == window(0).until
      assert current.group_state == attempt.group_state
      assert Repo.get!(Finding, finding.finding_id) == finding
    after
      :telemetry.detach(id)
    end
  end

  defp wait_until(check), do: wait_until(check, System.monotonic_time(:millisecond) + 5000)

  defp wait_until(check, deadline) do
    if check.() do
      :ok
    else
      assert System.monotonic_time(:millisecond) < deadline

      receive do
      after
        5 -> wait_until(check, deadline)
      end
    end
  end
end
