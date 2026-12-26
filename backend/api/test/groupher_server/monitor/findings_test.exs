defmodule GroupherServer.Test.Monitor.FindingsTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query

  alias GroupherServer.{CMS, Monitor, Repo}
  alias CMS.Command.Receipt.Outcomes
  alias CMS.Model.CommandReceipt
  alias Monitor.Findings
  alias Monitor.Findings.{Workflow, Window}
  alias Monitor.Findings.Model.DetectorState

  @old_window ~U[2026-12-14 10:00:00Z]
  @new_window ~U[2026-12-14 10:05:00Z]

  setup do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    %{scope: {:community, community.id}, community: community}
  end

  test "按本地午夜分组，计数覆盖全部筛选结果并隔离游标", %{scope: scope} do
    {:ok, window} = Window.new(scope, %{until: @new_window})
    now = DateTime.utc_now(:second)
    today = DateTime.new!(DateTime.to_date(now), ~T[00:00:00]) |> DateTime.add(-8, :hour)

    periods = %{
      tomorrow: DateTime.add(today, 1, :day),
      today: today,
      yesterday: DateTime.add(today, -1, :day),
      week: DateTime.add(today, -6, :day),
      month: DateTime.add(today, -29, :day)
    }

    cases = [{"today", today}, {"yesterday", DateTime.add(today, -1)}, {"unknown", nil}]
    candidates = Enum.map(cases, fn {name, _} -> %{candidate() | reason: name} end)
    assert {:ok, %{result: :applied}} = publish(window, "fixture", 1, candidates)
    alias Monitor.Findings.Model.Finding

    for {name, created_at} <- cases do
      Repo.update_all(
        from(f in Finding, where: f.scope_key == ^window.scope_key and f.reason == ^name),
        set: [created_at: created_at]
      )
    end

    options = %{periods: periods, first: 1, source: "logs"}

    assert {:ok, %{entries: [first], groups: groups, end_cursor: cursor}} =
             Findings.list(scope, options)

    assert %{period: :today, reason: "today", created_at: ^today} = first

    assert groups == [
             %{period: :today, count: 1},
             %{period: :yesterday, count: 1},
             %{period: :unknown, count: 1}
           ]

    assert {:ok, %{entries: [second], groups: ^groups, end_cursor: next}} =
             Findings.list(scope, Map.put(options, :cursor, cursor))

    assert %{period: :yesterday, reason: "yesterday"} = second

    assert {:ok, %{entries: [%{period: :unknown, created_at: nil}], has_next_page: false}} =
             Findings.list(scope, Map.put(options, :cursor, next))

    shifted = Map.new(periods, fn {key, boundary} -> {key, DateTime.add(boundary, 1, :day)} end)

    assert {:error, :invalid_finding_cursor} =
             Findings.list(
               scope,
               options |> Map.put(:periods, shifted) |> Map.put(:cursor, cursor)
             )

    assert {:ok, _} =
             publish(
               %{window | until: DateTime.add(window.until, 1)},
               "fixture",
               1,
               candidates
             )

    assert {:ok, %{entries: [%{created_at: ^today}]}} =
             Findings.list(scope, Map.put(options, :from, today))
  end

  test "首次零命中推进截止点，晚到旧任务、重复窗口和旧版本均无法写回", %{scope: scope} do
    {:ok, older} = Window.new(scope, %{until: @old_window})
    {:ok, newer} = Window.new(scope, %{until: @new_window})
    {:ok, next} = Window.new(scope, %{until: DateTime.add(@new_window, 300, :second)})

    assert {:ok, %{result: :applied, findings: 0}} = publish(newer, "fixture", 2, [])
    assert {:ok, %{result: :stale}} = publish(older, "fixture", 2, [candidate()])
    assert {:ok, %{result: :stale}} = publish(newer, "fixture", 2, [candidate()])
    assert {:ok, %{result: :stale}} = publish(next, "fixture", 1, [candidate()])

    assert {:ok, %{entries: []}} = Findings.list(scope, %{include_inactive: true})

    state = Repo.get_by!(DetectorState, scope_key: newer.scope_key, detector: "fixture")
    assert state.completed_until == @new_window
    assert state.detector_version == 2

    assert state.completed_ingested_before == @new_window

    {:ok, late} =
      Window.new(scope, %{
        until: @new_window,
        ingested_before: DateTime.add(@new_window, 60, :second)
      })

    assert {:ok, %{result: :applied}} = publish(late, "fixture", 2, [candidate()])
    assert {:ok, %{result: :stale}} = publish(newer, "fixture", 2, [])
    assert {:ok, %{result: :stale}} = publish(late, "fixture", 2, [])
    assert Repo.reload!(state).completed_ingested_before == late.ingested_before
  end

  test "游标签名绑定实际分页位置" do
    binding = {:community, 123}
    now = DateTime.utc_now()
    id = Ecto.UUID.generate()

    assert {:ok, cursor} = Monitor.Findings.Cursor.encode(binding, {2, now, id})
    assert {:ok, {2, ^now, ^id}} = Monitor.Findings.Cursor.decode(binding, cursor)

    forged =
      cursor
      |> Base.url_decode64!(padding: false)
      |> Jason.decode!()
      |> put_in(
        ["payload", "cursor"],
        Jason.encode!([3, DateTime.to_unix(now, :microsecond), id])
      )
      |> Jason.encode!()
      |> Base.url_encode64(padding: false)

    assert {:error, :invalid_finding_cursor} = Monitor.Findings.Cursor.decode(binding, forged)
  end

  test "写回失败同时保留上次已匹配的发现和截止点", %{scope: scope} do
    {:ok, older} = Window.new(scope, %{until: @old_window})
    {:ok, newer} = Window.new(scope, %{until: @new_window})

    assert {:ok, %{result: :applied}} = publish(older, "fixture", 1, [candidate()])

    assert {:error, :finding_write_unavailable} =
             publish(newer, "fixture", 1, [%{candidate() | reason: nil}])

    assert {:ok, %{entries: [%{active: true, reason: "projected"}]}} = Findings.list(scope, %{})

    assert Repo.get_by!(DetectorState, scope_key: older.scope_key, detector: "fixture").completed_until ==
             @old_window
  end

  test "两连接并发首次写回时，先提交的零命中阻止旧任务新建发现" do
    alias Ecto.Adapters.SQL.Sandbox

    {:ok, older} = Window.new(:global, %{until: @old_window})
    {:ok, newer} = Window.new(:global, %{until: @new_window})
    detector = "fixture-#{Ecto.UUID.generate()}"
    owner = self()

    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        Repo.delete_all(from(f in Monitor.Findings.Model.Finding, where: f.detector == ^detector))

        Repo.delete_all(from(s in DetectorState, where: s.detector == ^detector))
      end)
    end)

    latest =
      Task.async(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          Repo.transact_result(fn ->
            result = publish(newer, detector, 1, [])
            send(owner, {:window_written, self()})
            assert_receive :release_window, 5_000
            result
          end)
        end)
      end)

    assert_receive {:window_written, writer}, 5_000

    late =
      Task.async(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          send(owner, :older_attempt_started)
          publish(older, detector, 1, [candidate()])
        end)
      end)

    assert_receive :older_attempt_started, 5_000
    assert Task.yield(late, 50) == nil
    send(writer, :release_window)

    assert {:ok, %{result: :applied, findings: 0}} = Task.await(latest)
    assert {:ok, %{result: :stale, findings: 0}} = Task.await(late)

    refute Repo.exists?(from(f in Monitor.Findings.Model.Finding, where: f.detector == ^detector))
  end

  test "查询失败不推进；回执确认后发现消退并保留稳定 ID", %{scope: scope, community: community} do
    now = DateTime.utc_now(:second)
    occurred_at = DateTime.add(now, -600, :second)
    id = Ecto.UUID.generate()

    pending = %{
      state: :unconfirmed,
      inserted_at: occurred_at,
      operation_ref: Ecto.UUID.generate()
    }

    key = {"user", "9", id}

    {:ok, first} = write_command(community.id, occurred_at, command_id: id)
    {:ok, second} = write_command(community.id, occurred_at, command_id: id)
    {:ok, missing} = write_command(community.id, occurred_at, command_id: Ecto.UUID.generate())
    {:ok, anonymous} = write_command(community.id, occurred_at, initiator_type: nil)

    window = %{
      until: now,
      ingested_before:
        next_cutoff([
          first.inserted_at,
          second.inserted_at,
          missing.inserted_at,
          anonymous.inserted_at
        ])
    }

    read_pending = fn _keys, _at -> {:ok, %{key => pending}} end

    assert {:ok, %{result: :applied}} =
             scan(
               scope,
               :command_pending,
               Map.put(window, :receipt_outcomes, read_pending)
             )

    assert {:ok, %{entries: [%{finding_id: finding_id, occurrences: 2, metrics: metrics}]}} =
             Findings.list(scope, %{})

    assert metrics["commands"] == 1
    assert metrics["unverifiable_commands"] == 1
    assert metrics["missing_identity_attempts"] == 1
    assert {:ok, %{entries: [evidence]}} = Findings.evidence(scope, finding_id, %{limit: 1})
    assert evidence.operation_ref == pending.operation_ref
    assert evidence.detected_status == "unconfirmed"
    assert {:error, :finding_not_found} = Findings.detail(:global, finding_id)

    next_window = %{
      until: DateTime.add(now, 2, :second),
      ingested_before: next_cutoff([window.ingested_before, DateTime.add(now, 2)])
    }

    fail_read = fn _keys, _at -> {:error, :fixture_read_failed} end

    assert {:error, :fixture_read_failed} =
             scan(
               scope,
               :command_pending,
               Map.put(next_window, :receipt_outcomes, fail_read)
             )

    assert {:ok, %{active: true}} = Findings.detail(scope, finding_id)
    {:ok, identity} = Window.identity(scope)

    assert Repo.get_by!(DetectorState, scope_key: identity.scope_key, detector: "command_pending").completed_until ==
             now

    confirmed = fn _keys, _at -> {:ok, %{key => %{pending | state: :confirmed}}} end

    assert {:ok, %{result: :applied, findings: 0}} =
             scan(
               scope,
               :command_pending,
               Map.put(next_window, :receipt_outcomes, confirmed)
             )

    assert {:ok, %{entries: []}} = Findings.list(scope, %{})
    assert {:ok, %{active: false, finding_id: ^finding_id}} = Findings.detail(scope, finding_id)

    assert {:ok,
            %{
              entries: [
                %{
                  detected_status: "unconfirmed",
                  current_status: "confirmed",
                  rechecked_at: %DateTime{}
                } = entry
                | _
              ]
            }} =
             Findings.evidence(scope, finding_id, %{receipt_outcomes: confirmed})

    refute Map.has_key?(entry, :receipt_identity)
  end

  test "批量读取区分仍可恢复、结果过期、身份过期及缺少权威记录" do
    at = DateTime.utc_now(:second)
    before = DateTime.add(at, -3_600, :second)
    after_hour = DateTime.add(at, 3_600, :second)
    retained = DateTime.add(at, 3, :day)

    current = receipt(at, after_hour, retained, %{"version" => 1})
    expired = receipt(at, before, retained, nil)
    deleted = receipt(at, before, before, nil)
    pending = receipt(at, after_hour, retained, nil)

    [current_key, result_key, identity_key, pending_key] =
      Enum.map([current, expired, deleted, pending], &receipt_key/1)

    absent = {"user", "7", Ecto.UUID.generate()}

    assert {:ok, states} =
             Outcomes.read([current_key, result_key, identity_key, pending_key, absent], at)

    assert states[current_key].state == :confirmed
    assert states[result_key].state == :result_expired
    assert states[identity_key].state == :identity_expired
    assert states[pending_key].state == :unconfirmed
    refute Map.has_key?(states, absent)
  end

  test "复用的回执不会归到旧 Command 事件", %{scope: scope, community: community} do
    now = DateTime.utc_now(:second)
    occurred = DateTime.add(now, -600, :second)
    id = Ecto.UUID.generate()
    key = {"user", "9", id}
    {:ok, event} = write_command(community.id, occurred, command_id: id)

    assert {:ok, %{result: :applied, findings: 0}} =
             scan(scope, :command_pending, %{
               until: now,
               ingested_before: DateTime.add(event.inserted_at, 1),
               receipt_outcomes: fn _, _ ->
                 {:ok,
                  %{
                    key => %{
                      state: :unconfirmed,
                      inserted_at: now,
                      operation_ref: Ecto.UUID.generate()
                    }
                  }}
               end
             })
  end

  test "round2 Logs实际迁移初始化known unknown及嵌套状态后仍能扫描新B", %{scope: scope, community: community} do
    now = DateTime.utc_now(:second)

    a = %{
      change_id: 701,
      ticket_id: Ecto.UUID.generate(),
      operation_ref: Ecto.UUID.generate(),
      initiator_key: "1"
    }

    b = %{a | change_id: 702, ticket_id: Ecto.UUID.generate()}
    assert {:ok, event_a} = ticket_event(community.id, "failed", [a], DateTime.add(now, -600))

    assert {:ok, _} =
             scan(scope, :ticket_projection_failure, %{
               from: DateTime.add(now, -900),
               until: DateTime.add(now, -300),
               ingested_before: DateTime.add(event_a.inserted_at, 1)
             })

    finding =
      Repo.get_by!(Monitor.Findings.Model.Finding,
        scope_key: "community:#{community.id}",
        detector: "ticket_projection_failure"
      )

    [known] = finding.evidence_refs
    missing = Ecto.UUID.generate()
    cleared = Ecto.UUID.generate()

    metadata =
      finding.evidence_metadata
      |> Map.delete("outstanding")
      |> Map.put(cleared, %{"detected_status" => "no_pending_input"})

    refs = [known, missing, cleared]
    snapshot = %{"evidence_refs" => refs, "evidence_metadata" => metadata}

    finding
    |> Ecto.Changeset.change(
      evidence_refs: refs,
      evidence_metadata: metadata,
      recurrence_snapshot: snapshot
    )
    |> Repo.update!()

    state =
      Repo.get_by!(DetectorState,
        scope_key: "community:#{community.id}",
        detector: "ticket_projection_failure"
      )

    groups =
      Map.new(state.group_state, fn {key, group} ->
        {key, Map.put(group, "snapshot", snapshot)}
      end)

    state |> Ecto.Changeset.change(group_state: groups, group_baseline: groups) |> Repo.update!()
    module = GroupherServer.Repo.Migrations.MonitorLogOutstanding

    unless Code.ensure_loaded?(module) do
      Code.require_file(
        Path.join(
          File.cwd!(),
          "priv/repo/migrations/20261219000200_monitor_log_outstanding.exs"
        )
      )
    end

    assert {:ok, _} =
             Repo.transaction(fn ->
               Ecto.Migration.Runner.run(Repo, Repo.config(), 0, module, :forward, :up, :up,
                 log: false
               )
             end)

    upgraded = Repo.get!(Monitor.Findings.Model.Finding, finding.finding_id)

    assert [%{"change_id" => 701}] =
             Enum.map(
               upgraded.evidence_metadata["outstanding"][known]["records"],
               &Map.take(&1, ["change_id"])
             )

    assert upgraded.evidence_metadata["outstanding"][missing]["state"] == "unknown"
    refute Map.has_key?(upgraded.evidence_metadata["outstanding"], cleared)

    assert upgraded.recurrence_snapshot["evidence_metadata"]["outstanding"][missing]["state"] ==
             "unknown"

    updated_state = Repo.get!(DetectorState, state.id)

    assert Enum.all?(updated_state.group_baseline, fn {_, group} ->
             group["snapshot"]["evidence_metadata"]["outstanding"][missing]["state"] == "unknown"
           end)

    assert {:ok, event_b} = ticket_event(community.id, "failed", [b], DateTime.add(now, -60))

    opts = %{
      from: DateTime.add(now, -300),
      until: now,
      ingested_before: DateTime.add(event_b.inserted_at, 1)
    }

    assert {:ok, _} = scan(scope, :ticket_projection_failure, opts)
    assert {:ok, current} = Findings.detail(scope, finding.finding_id)
    assert current.last_seen_at == DateTime.add(now, -60)
    assert {:ok, rebuilt} = ticket_event(community.id, "rebuilt", [b], DateTime.add(now, -10))

    assert {:ok, _} =
             scan(scope, :ticket_projection_failure, %{
               opts
               | ingested_before: next_cutoff([rebuilt.inserted_at, opts.ingested_before])
             })

    assert {:ok, %{active: true}} = Findings.detail(scope, finding.finding_id)
  end

  test "round2 Command历史A过留存后新B可触发且B确认不能关闭未知A", %{scope: scope, community: community} do
    now = DateTime.utc_now(:second)
    old = DateTime.add(now, -31, :day)
    a = receipt(DateTime.add(old, -1), DateTime.add(now, 3600), DateTime.add(now, 86400), nil)
    b = receipt(DateTime.add(now, -601), DateTime.add(now, 3600), DateTime.add(now, 86400), nil)

    assert {:ok, event_a} =
             write_command(community.id, old,
               command_id: a.command_id,
               initiator_key: a.initiator_key
             )

    common = %{
      receipt_outcomes: &CMS.command_receipt_outcomes/2,
      ingested_before: DateTime.add(event_a.inserted_at, 1)
    }

    assert {:ok, _} =
             scan(
               scope,
               :command_pending,
               Map.merge(common, %{from: DateTime.add(old, -300), until: DateTime.add(old, 600)})
             )

    finding =
      Repo.get_by!(Monitor.Findings.Model.Finding,
        scope_key: "community:#{community.id}",
        detector: "command_pending"
      )

    assert finding.active

    assert {:ok, event_b} =
             write_command(community.id, DateTime.add(now, -600),
               command_id: b.command_id,
               initiator_key: b.initiator_key
             )

    opts =
      Map.merge(common, %{
        from: DateTime.add(now, -900),
        until: now,
        ingested_before: DateTime.add(event_b.inserted_at, 1)
      })

    assert {:ok, _} = scan(scope, :command_pending, opts)
    assert {:ok, current} = Findings.detail(scope, finding.finding_id)
    assert current.last_seen_at == DateTime.add(now, -600)

    assert {:ok, %{entries: entries}} =
             Findings.evidence(scope, finding.finding_id, %{
               receipt_outcomes: &CMS.command_receipt_outcomes/2
             })

    assert Enum.any?(entries, &(&1.occurred_at == DateTime.add(now, -600)))
    b |> Ecto.Changeset.change(confirmation: %{"version" => 1}) |> Repo.update!()

    assert {:ok, _} =
             scan(scope, :command_pending, %{
               opts
               | ingested_before: DateTime.add(opts.ingested_before, 1)
             })

    assert {:ok, current} = Findings.detail(scope, finding.finding_id)
    assert current.active
  end

  test "round2 Command retained A在新窗口外仍可从Finding实际下钻", %{scope: scope, community: community} do
    now = DateTime.utc_now(:second)
    old = DateTime.add(now, -1200)
    a = receipt(DateTime.add(old, -1), DateTime.add(now, 3600), DateTime.add(now, 86400), nil)
    b = receipt(DateTime.add(now, -601), DateTime.add(now, 3600), DateTime.add(now, 86400), nil)

    assert {:ok, event_a} =
             write_command(community.id, old,
               command_id: a.command_id,
               initiator_key: a.initiator_key
             )

    common = %{
      receipt_outcomes: &CMS.command_receipt_outcomes/2,
      ingested_before: DateTime.add(event_a.inserted_at, 1)
    }

    assert {:ok, _} =
             scan(
               scope,
               :command_pending,
               Map.merge(common, %{from: DateTime.add(old, -300), until: DateTime.add(old, 600)})
             )

    finding =
      Repo.get_by!(Monitor.Findings.Model.Finding,
        scope_key: "community:#{community.id}",
        detector: "command_pending"
      )

    assert finding.active

    assert {:ok, event_b} =
             write_command(community.id, DateTime.add(now, -600),
               command_id: b.command_id,
               initiator_key: b.initiator_key
             )

    opts =
      Map.merge(common, %{
        from: DateTime.add(now, -900),
        until: now,
        ingested_before: DateTime.add(event_b.inserted_at, 1)
      })

    assert {:ok, _} = scan(scope, :command_pending, opts)
    assert {:ok, current} = Findings.detail(scope, finding.finding_id)
    assert current.last_seen_at == DateTime.add(now, -600)

    assert {:ok, %{entries: entries}} =
             Findings.evidence(scope, finding.finding_id, %{
               receipt_outcomes: &CMS.command_receipt_outcomes/2
             })

    assert Enum.any?(entries, &(&1.occurred_at == DateTime.add(now, -600)))
    assert Enum.any?(entries, &(&1.occurred_at == old))
    b |> Ecto.Changeset.change(confirmation: %{"version" => 1}) |> Repo.update!()

    assert {:ok, _} =
             scan(scope, :command_pending, %{
               opts
               | ingested_before: DateTime.add(opts.ingested_before, 1)
             })

    assert {:ok, current} = Findings.detail(scope, finding.finding_id)
    assert current.active
  end

  test "round2 retained过期回执A保留原检测状态与operation_ref", %{scope: scope, community: community} do
    now = DateTime.utc_now(:second)
    old = DateTime.add(now, -1200)
    a = receipt(DateTime.add(old, -1), DateTime.add(now, -1), DateTime.add(now, 86400), nil)
    b = receipt(DateTime.add(now, -601), DateTime.add(now, 3600), DateTime.add(now, 86400), nil)

    assert {:ok, event_a} =
             write_command(community.id, old,
               command_id: a.command_id,
               initiator_key: a.initiator_key
             )

    Repo.update_all(from(e in Monitor.Logs.Model.Event, where: e.event_id == ^event_a.event_id),
      set: [inserted_at: DateTime.add(old, 1)]
    )

    common = %{receipt_outcomes: &CMS.command_receipt_outcomes/2}

    assert {:ok, _} =
             scan(
               scope,
               :command_pending,
               Map.merge(common, %{
                 from: DateTime.add(old, -300),
                 until: DateTime.add(old, 600),
                 ingested_before: DateTime.add(old, 601)
               })
             )

    finding =
      Repo.get_by!(Monitor.Findings.Model.Finding,
        scope_key: "community:#{community.id}",
        detector: "command_pending"
      )

    assert finding.active

    assert {:ok, event_b} =
             write_command(community.id, DateTime.add(now, -600),
               command_id: b.command_id,
               initiator_key: b.initiator_key
             )

    opts =
      Map.merge(common, %{
        from: DateTime.add(now, -900),
        until: now,
        ingested_before: DateTime.add(event_b.inserted_at, 1)
      })

    assert {:ok, _} = scan(scope, :command_pending, opts)
    assert {:ok, current} = Findings.detail(scope, finding.finding_id)
    assert current.last_seen_at == DateTime.add(now, -600)

    assert {:ok, %{entries: entries}} =
             Findings.evidence(scope, finding.finding_id, %{
               receipt_outcomes: &CMS.command_receipt_outcomes/2
             })

    assert Enum.any?(entries, &(&1.occurred_at == DateTime.add(now, -600)))
    evidence_a = Enum.find(entries, &(&1.occurred_at == old))
    assert evidence_a.detected_status == "unconfirmed"
    assert evidence_a.operation_ref == a.operation_ref
    b |> Ecto.Changeset.change(confirmation: %{"version" => 1}) |> Repo.update!()

    assert {:ok, _} =
             scan(scope, :command_pending, %{
               opts
               | ingested_before: DateTime.add(opts.ingested_before, 1)
             })

    assert {:ok, current} = Findings.detail(scope, finding.finding_id)
    assert current.active
  end

  test "round2 Command旧A回执结果过期后B确认仍不清除未知A", %{scope: scope, community: community} do
    now = DateTime.utc_now(:second)
    old = DateTime.add(now, -31, :day)
    a = receipt(DateTime.add(old, -1), DateTime.add(now, -1), DateTime.add(now, 86400), nil)
    b = receipt(DateTime.add(now, -601), DateTime.add(now, 3600), DateTime.add(now, 86400), nil)

    assert {:ok, event_a} =
             write_command(community.id, old,
               command_id: a.command_id,
               initiator_key: a.initiator_key
             )

    Repo.update_all(from(e in Monitor.Logs.Model.Event, where: e.event_id == ^event_a.event_id),
      set: [inserted_at: DateTime.add(old, 1)]
    )

    common = %{receipt_outcomes: &CMS.command_receipt_outcomes/2}

    assert {:ok, _} =
             scan(
               scope,
               :command_pending,
               Map.merge(common, %{
                 from: DateTime.add(old, -300),
                 until: DateTime.add(old, 600),
                 ingested_before: DateTime.add(old, 601)
               })
             )

    finding =
      Repo.get_by!(Monitor.Findings.Model.Finding,
        scope_key: "community:#{community.id}",
        detector: "command_pending"
      )

    assert finding.active

    assert {:ok, event_b} =
             write_command(community.id, DateTime.add(now, -600),
               command_id: b.command_id,
               initiator_key: b.initiator_key
             )

    opts =
      Map.merge(common, %{
        from: DateTime.add(now, -900),
        until: now,
        ingested_before: DateTime.add(event_b.inserted_at, 1)
      })

    assert {:ok, _} = scan(scope, :command_pending, opts)
    assert {:ok, current} = Findings.detail(scope, finding.finding_id)
    assert current.last_seen_at == DateTime.add(now, -600)

    assert {:ok, %{entries: entries}} =
             Findings.evidence(scope, finding.finding_id, %{
               receipt_outcomes: &CMS.command_receipt_outcomes/2
             })

    assert Enum.any?(entries, &(&1.occurred_at == DateTime.add(now, -600)))
    b |> Ecto.Changeset.change(confirmation: %{"version" => 1}) |> Repo.update!()

    assert {:ok, _} =
             scan(scope, :command_pending, %{
               opts
               | until: DateTime.add(now, 300),
                 from: DateTime.add(now, -600),
                 ingested_before: next_cutoff([opts.ingested_before, DateTime.add(now, 300)])
             })

    assert {:ok, current} = Findings.detail(scope, finding.finding_id)
    assert current.active
  end

  test "round2 Ticket已明确恢复A过留存不压制B且B恢复可关闭", %{scope: scope, community: community} do
    now = DateTime.utc_now(:second)
    old = DateTime.add(now, -31, :day)

    a = %{
      change_id: 601,
      ticket_id: Ecto.UUID.generate(),
      operation_ref: Ecto.UUID.generate(),
      initiator_key: "1"
    }

    b = %{a | change_id: 602, ticket_id: Ecto.UUID.generate()}
    assert {:ok, event_a} = ticket_event(community.id, "failed", [a], old)

    assert {:ok, _} =
             scan(scope, :ticket_projection_failure, %{
               from: DateTime.add(old, -300),
               until: DateTime.add(old, 300),
               ingested_before: DateTime.add(event_a.inserted_at, 1)
             })

    finding =
      Repo.get_by!(Monitor.Findings.Model.Finding,
        scope_key: "community:#{community.id}",
        detector: "ticket_projection_failure"
      )

    assert {:ok, rebuilt_a} = ticket_event(community.id, "rebuilt", [a], DateTime.add(old, 301))

    assert {:ok, _} =
             scan(scope, :ticket_projection_failure, %{
               from: DateTime.add(old, -300),
               until: DateTime.add(old, 600),
               ingested_before: DateTime.add(rebuilt_a.inserted_at, 1)
             })

    assert {:ok, %{active: false}} = Findings.detail(scope, finding.finding_id)
    assert {:ok, event_b} = ticket_event(community.id, "failed", [b], DateTime.add(now, -60))

    opts = %{
      from: DateTime.add(now, -300),
      until: now,
      ingested_before: DateTime.add(event_b.inserted_at, 1)
    }

    assert {:ok, _} = scan(scope, :ticket_projection_failure, opts)
    assert {:ok, current} = Findings.detail(scope, finding.finding_id)
    assert current.last_seen_at == DateTime.add(now, -60)
    assert current.active
    assert {:ok, rebuilt_b} = ticket_event(community.id, "rebuilt", [b], DateTime.add(now, -10))

    assert {:ok, _} =
             scan(scope, :ticket_projection_failure, %{
               opts
               | ingested_before: next_cutoff([rebuilt_b.inserted_at, opts.ingested_before])
             })

    assert {:ok, %{active: false}} = Findings.detail(scope, finding.finding_id)
  end

  test "round2 过留存未恢复历史A不压制Ticket新B异常", %{community: community, scope: scope} do
    now = DateTime.utc_now(:second)
    old = DateTime.add(now, -31, :day)

    a = %{
      change_id: 401,
      ticket_id: Ecto.UUID.generate(),
      operation_ref: Ecto.UUID.generate(),
      initiator_key: "1"
    }

    b = %{a | change_id: 402, ticket_id: Ecto.UUID.generate()}
    assert {:ok, event_a} = ticket_event(community.id, "failed", [a], old)

    assert {:ok, _} =
             scan(scope, :ticket_projection_failure, %{
               from: DateTime.add(old, -300),
               until: DateTime.add(old, 300),
               ingested_before: DateTime.add(event_a.inserted_at, 1)
             })

    original =
      Repo.get_by!(Monitor.Findings.Model.Finding,
        scope_key: "community:#{community.id}",
        detector: "ticket_projection_failure"
      )

    assert original.active
    assert {:ok, event_b} = ticket_event(community.id, "failed", [b], DateTime.add(now, -60))
    cutoff = DateTime.add(event_b.inserted_at, 1)

    assert {:ok, _} =
             scan(scope, :ticket_projection_failure, %{
               from: DateTime.add(now, -300),
               until: now,
               ingested_before: cutoff
             })

    assert {:ok, current} = Findings.detail(scope, original.finding_id)
    assert current.last_seen_at == DateTime.add(now, -60)
    assert {:ok, %{entries: entries}} = Findings.evidence(scope, original.finding_id, %{})
    assert Enum.any?(entries, &(&1.occurred_at == DateTime.add(now, -60)))
    assert {:ok, rebuilt} = ticket_event(community.id, "rebuilt", [b], DateTime.add(now, -10))

    assert {:ok, _} =
             scan(scope, :ticket_projection_failure, %{
               from: DateTime.add(now, -300),
               until: now,
               ingested_before: next_cutoff([rebuilt.inserted_at, cutoff])
             })

    assert {:ok, current} = Findings.detail(scope, original.finding_id)
    assert current.active
  end

  test "round2 保留中历史A与新B实际证据跨window.from且跨社区拒绝", %{community: community, scope: scope} do
    now = DateTime.utc_now(:second)

    a = %{
      change_id: 501,
      ticket_id: Ecto.UUID.generate(),
      operation_ref: Ecto.UUID.generate(),
      initiator_key: "1"
    }

    b = %{a | change_id: 502, ticket_id: Ecto.UUID.generate()}
    assert {:ok, event_a} = ticket_event(community.id, "failed", [a], DateTime.add(now, -600))

    assert {:ok, _} =
             scan(scope, :ticket_projection_failure, %{
               from: DateTime.add(now, -900),
               until: DateTime.add(now, -300),
               ingested_before: DateTime.add(event_a.inserted_at, 1)
             })

    assert {:ok, event_b} = ticket_event(community.id, "failed", [b], DateTime.add(now, -60))

    opts = %{
      from: DateTime.add(now, -300),
      until: now,
      ingested_before: DateTime.add(event_b.inserted_at, 1)
    }

    assert {:ok, _} = scan(scope, :ticket_projection_failure, opts)
    assert {:ok, %{entries: [finding]}} = Findings.list(scope, %{})
    assert {:ok, %{entries: entries}} = Findings.evidence(scope, finding.finding_id, %{})
    assert Enum.any?(entries, &(&1.occurred_at == DateTime.add(now, -600)))

    assert {:error, _} =
             Findings.evidence({:community, community.id + 10_000_000}, finding.finding_id, %{})

    assert {:ok, rebuilt} = ticket_event(community.id, "rebuilt", [b], DateTime.add(now, -10))

    assert {:ok, _} =
             scan(scope, :ticket_projection_failure, %{
               opts
               | ingested_before: next_cutoff([rebuilt.inserted_at, opts.ingested_before])
             })

    assert {:ok, current} = Findings.detail(scope, finding.finding_id)
    assert current.active
    assert {:ok, %{entries: revised}} = Findings.evidence(scope, finding.finding_id, %{})
    assert Enum.any?(revised, &(&1.occurred_at == DateTime.add(now, -600)))
  end

  test "历史only Ticket输入仍是实际核验样本，当前无事件不代表无样本", %{scope: scope, community: community} do
    now = DateTime.utc_now(:second)

    input = %{
      change_id: 301,
      ticket_id: Ecto.UUID.generate(),
      operation_ref: Ecto.UUID.generate(),
      initiator_key: "1"
    }

    assert {:ok, event} = ticket_event(community.id, "failed", [input], DateTime.add(now, -600))

    assert {:ok, _} =
             scan(scope, :ticket_projection_failure, %{
               from: DateTime.add(now, -900),
               until: DateTime.add(now, -300),
               ingested_before: DateTime.add(event.inserted_at, 1)
             })

    {:ok, window} =
      Window.new(scope, %{
        from: DateTime.add(now, -300),
        until: now,
        ingested_before: DateTime.add(event.inserted_at, 1)
      })

    assert {:ok, result} = Monitor.Findings.TicketProjectionFailure.detect(window, %{})
    assert result.validity == :valid
    assert result.sample_count == 1
    assert [%{outcome: :hit, sample_count: 1}] = result.groups
  end

  test "Command旧A滑窗后B命中再确认不能丢弃A未确认回执", %{scope: scope, community: community} do
    now = DateTime.utc_now(:second)
    a = receipt(DateTime.add(now, -900), DateTime.add(now, 3600), DateTime.add(now, 86400), nil)
    b = receipt(DateTime.add(now, -600), DateTime.add(now, 3600), DateTime.add(now, 86400), nil)

    assert {:ok, event_a} =
             write_command(community.id, DateTime.add(now, -800),
               command_id: a.command_id,
               initiator_key: a.initiator_key
             )

    assert {:ok, _} =
             scan(scope, :command_pending, %{
               from: DateTime.add(now, -1000),
               until: DateTime.add(now, -400),
               ingested_before: DateTime.add(event_a.inserted_at, 1),
               receipt_outcomes: &CMS.command_receipt_outcomes/2
             })

    assert {:ok, event_b} =
             write_command(community.id, DateTime.add(now, -500),
               command_id: b.command_id,
               initiator_key: b.initiator_key
             )

    assert {:ok, _} =
             scan(scope, :command_pending, %{
               from: DateTime.add(now, -600),
               until: now,
               ingested_before: DateTime.add(event_b.inserted_at, 1),
               receipt_outcomes: &CMS.command_receipt_outcomes/2
             })

    b |> Ecto.Changeset.change(confirmation: %{"version" => 1}) |> Repo.update!()

    assert {:ok, _} =
             scan(scope, :command_pending, %{
               from: DateTime.add(now, -600),
               until: DateTime.add(now, 300),
               ingested_before: next_cutoff([event_b.inserted_at, DateTime.add(now, 300)]),
               receipt_outcomes: &CMS.command_receipt_outcomes/2
             })

    assert {:ok, %{entries: [finding]}} = Findings.list(scope, %{})
    assert finding.active
  end

  test "Collector启动后的真实Job用Command权威回执触发与恢复", %{scope: scope, community: community} do
    now = DateTime.utc_now(:second)
    at = DateTime.add(now, -600)
    r = receipt(at, DateTime.add(now, 3600), DateTime.add(now, 86400), nil)

    assert {:ok, _} =
             write_command(community.id, at,
               command_id: r.command_id,
               initiator_key: r.initiator_key
             )

    Repo.update_all(from(e in Monitor.Logs.Model.Event, where: e.community_id == ^community.id),
      set: [inserted_at: DateTime.add(now, -1)]
    )

    assert {:ok, _} = GroupherServer.Jobs.CommunityFindings.perform(%Oban.Job{})
    assert {:ok, %{entries: [finding]}} = Findings.list(scope, %{})
    assert finding.active
    r |> Ecto.Changeset.change(confirmation: %{"version" => 1}) |> Repo.update!()

    receive do
    after
      1100 -> :ok
    end

    assert {:ok, _} = GroupherServer.Jobs.CommunityFindings.perform(%Oban.Job{})
    assert {:ok, current} = Findings.detail(scope, finding.finding_id)
    refute current.active
  end

  test "Collector刚重启后的真实Job仍能确认具体Ticket失败与恢复", %{scope: scope, community: community} do
    now = DateTime.utc_now(:second)

    input = %{
      change_id: 201,
      ticket_id: Ecto.UUID.generate(),
      operation_ref: Ecto.UUID.generate(),
      initiator_key: "1"
    }

    assert {:ok, _} = ticket_event(community.id, "failed", [input], DateTime.add(now, -10))

    Repo.update_all(from(e in Monitor.Logs.Model.Event, where: e.community_id == ^community.id),
      set: [inserted_at: DateTime.add(now, -1)]
    )

    assert {:ok, _} = GroupherServer.Jobs.CommunityFindings.perform(%Oban.Job{})
    assert {:ok, %{entries: [finding]}} = Findings.list(scope, %{})
    assert finding.active
    assert {:ok, _} = ticket_event(community.id, "rebuilt", [input], DateTime.add(now, -1))

    Repo.update_all(from(e in Monitor.Logs.Model.Event, where: e.community_id == ^community.id),
      set: [inserted_at: DateTime.add(now, -1)]
    )

    receive do
    after
      1100 -> :ok
    end

    assert {:ok, _} = GroupherServer.Jobs.CommunityFindings.perform(%Oban.Job{})
    assert {:ok, current} = Findings.detail(scope, finding.finding_id)
    refute current.active
  end

  test "其他工单恢复不能关闭窗口外尚未恢复的历史change", %{scope: scope, community: community} do
    now = DateTime.utc_now(:second)

    a = %{
      change_id: 101,
      ticket_id: Ecto.UUID.generate(),
      operation_ref: Ecto.UUID.generate(),
      initiator_key: "1"
    }

    b = %{a | change_id: 102, ticket_id: Ecto.UUID.generate()}
    assert {:ok, event_a} = ticket_event(community.id, "failed", [a], DateTime.add(now, -600))

    assert {:ok, _} =
             scan(scope, :ticket_projection_failure, %{
               from: DateTime.add(now, -900),
               until: DateTime.add(now, -300),
               ingested_before: DateTime.add(event_a.inserted_at, 1)
             })

    assert {:ok, event_b} = ticket_event(community.id, "failed", [b], DateTime.add(now, -120))
    assert {:ok, rebuilt} = ticket_event(community.id, "rebuilt", [b], DateTime.add(now, -60))

    assert {:ok, _} =
             scan(scope, :ticket_projection_failure, %{
               from: DateTime.add(now, -300),
               until: now,
               ingested_before: next_cutoff([event_b.inserted_at, rebuilt.inserted_at])
             })

    assert {:ok, %{entries: [finding]}} = Findings.list(scope, %{})
    assert finding.active
  end

  test "独立 Ticket 失败保留未知影响证据", %{scope: scope, community: community} do
    now = DateTime.utc_now(:second)

    assert {:ok, event} =
             ticket_event(community.id, "failed", [], DateTime.add(now, -60, :second))

    assert {:ok, %{result: :applied, findings: 1}} =
             scan(scope, :ticket_projection_failure, %{
               until: now,
               ingested_before: DateTime.add(event.inserted_at, 1)
             })

    assert {:ok,
            %{
              entries: [
                %{
                  finding_id: id,
                  metrics: %{
                    "pending_changes" => 0,
                    "tickets" => 0,
                    "unknown_impact_attempts" => 1
                  }
                }
              ]
            }} =
             Findings.list(scope, %{})

    assert {:ok, %{entries: [%{detected_status: "unknown_impact"}]}} =
             Findings.evidence(scope, id, %{})
  end

  test "Ticket 按变更排除已恢复影响，证据中的 Ticket 与用户必须属于同一输入", %{scope: scope, community: community} do
    now = DateTime.utc_now(:second)
    {:ok, alice_user} = db_insert(:user)
    {:ok, bob_user} = db_insert(:user)
    alice_ticket = Ecto.UUID.generate()
    bob_ticket = Ecto.UUID.generate()

    alice = %{
      change_id: 1,
      ticket_id: alice_ticket,
      initiator_key: Integer.to_string(alice_user.id),
      operation_ref: nil
    }

    bob = %{
      change_id: 2,
      ticket_id: bob_ticket,
      initiator_key: Integer.to_string(bob_user.id),
      operation_ref: nil
    }

    {:ok, first} =
      ticket_event(community.id, "failed", [alice, bob], DateTime.add(now, -600, :second))

    {:ok, second} =
      ticket_event(community.id, "failed", [alice], DateTime.add(now, -300, :second))

    {:ok, rebuilt} =
      ticket_event(community.id, "rebuilt", [alice], DateTime.add(now, -60, :second))

    assert {:ok, %{result: :applied}} =
             scan(scope, :ticket_projection_failure, %{
               until: now,
               ingested_before:
                 next_cutoff([first.inserted_at, second.inserted_at, rebuilt.inserted_at])
             })

    assert {:ok, %{entries: [%{finding_id: id, metrics: metrics}]}} = Findings.list(scope, %{})
    assert metrics["pending_changes"] == 1
    assert metrics["tickets"] == 1
    assert metrics["failed_attempts"] == 2

    assert {:ok, %{entries: []}} =
             Findings.evidence(scope, id, %{ticket_id: bob_ticket, login: alice_user.login})

    assert {:ok, %{entries: [%{detected_status: "unresolved", current_status: "unresolved"}]}} =
             Findings.evidence(scope, id, %{ticket_id: bob_ticket, login: bob_user.login})

    {:ok, _} = ticket_event(community.id, "published", [bob], now)

    assert {:ok,
            %{
              entries: [
                %{
                  detected_status: "unresolved",
                  current_status: "recovered",
                  inputs: [%{ticket_id: ^bob_ticket, current_status: "recovered"}]
                }
              ]
            }} =
             Findings.evidence(scope, id, %{ticket_id: bob_ticket, login: bob_user.login})
  end

  test "社区证据按当前快照判断过期，保留 Finding 历史首见时间", %{
    scope: scope,
    community: community
  } do
    now = DateTime.utc_now(:second)
    historical = DateTime.add(now, -40, :day)
    recent = DateTime.add(now, -1, :day)
    {:ok, old_event} = write_command(community.id, historical, %{})
    {:ok, recent_event} = write_command(community.id, recent, %{})

    # 入库截止为开区间，两条日志都必须严格早于首轮截止。
    latest_inserted_at = Enum.max([old_event.inserted_at, recent_event.inserted_at], DateTime)

    {:ok, first} =
      Window.new(scope, %{
        from: DateTime.add(historical, -1, :day),
        until: DateTime.add(latest_inserted_at, 1, :second)
      })

    {:ok, second} =
      Window.new(scope, %{from: first.from, until: DateTime.add(first.until, 1, :second)})

    current = %{
      candidate()
      | component: "command",
        first_seen_at: historical,
        last_seen_at: recent,
        evidence_refs: [old_event.event_id, recent_event.event_id]
    }

    assert {:ok, %{result: :applied}} = publish(first, "command_pending", 1, [current])
    assert {:ok, %{entries: [%{finding_id: id}]}} = Findings.list(scope, %{})
    assert {:ok, %{evidence_expired: true, entries: [_]}} = Findings.evidence(scope, id, %{})

    refreshed = %{current | first_seen_at: recent, evidence_refs: [recent_event.event_id]}

    assert {:ok, %{result: :applied}} =
             publish(second, "command_pending", 1, [refreshed])

    assert {:ok, %{first_seen_at: ^historical}} = Findings.detail(scope, id)
    assert {:ok, %{evidence_expired: false, entries: [_]}} = Findings.evidence(scope, id, %{})
  end

  # 入库截止点为开区间，重复扫描同一业务窗口还须推进上次截止点。
  defp next_cutoff(times) do
    times |> Enum.max(DateTime) |> DateTime.add(1, :second)
  end

  defp write_command(community, occurred_at, attrs) do
    defaults = %{
      community_id: community,
      component: "command",
      event: "command.unknown",
      outcome: "unknown",
      level: "warning",
      phase: "confirmation",
      occurred_at: occurred_at,
      initiator_type: "user",
      initiator_key: "9",
      command_id: Ecto.UUID.generate()
    }

    Monitor.record_log(Map.merge(defaults, Map.new(attrs)))
  end

  defp ticket_event(community, phase, inputs, occurred_at) do
    Repo.transact(fn ->
      Monitor.ticket_projection_record(
        %{
          community_id: community,
          component: "ticket_projection",
          event: "ticket_projection." <> phase,
          outcome: phase,
          level: "error",
          phase: phase,
          occurred_at: occurred_at
        },
        inputs
      )
    end)
  end

  defp receipt(at, result_until, identity_until, confirmation) do
    Repo.insert!(%CommandReceipt{
      initiator_type: "user",
      initiator_key: "7",
      command_id: Ecto.UUID.generate(),
      command: "article.update",
      resource_type: "post",
      resource_id: "100",
      intent_params: %{},
      confirmation: confirmation,
      expires_at: result_until,
      identity_expires_at: identity_until,
      inserted_at: DateTime.add(at, -1, :second)
    })
  end

  defp receipt_key(receipt) do
    {receipt.initiator_type, receipt.initiator_key, receipt.command_id}
  end

  defp publish(window, detector, version, candidates) do
    groups =
      Enum.map(candidates, fn candidate ->
        Map.take(candidate, [:source, :component, :reason])
        |> Map.merge(%{outcome: :hit, sample_count: candidate.occurrences, candidate: candidate})
      end)

    Workflow.publish(window, detector, version, %{
      groups: groups,
      validity: if(groups == [], do: :insufficient, else: :valid),
      sample_count: Enum.sum(Enum.map(groups, & &1.sample_count)),
      policy: %{step_seconds: 300, trigger_windows: 1, recovery_windows: 1, cooldown_seconds: 0}
    })
  end

  defp candidate do
    %{
      source: "logs",
      component: "ticket_projection",
      reason: "projected",
      title: "Fixture",
      occurrences: 1,
      metrics: %{},
      evidence_refs: [],
      first_seen_at: @old_window,
      last_seen_at: @old_window
    }
  end

  defp scan(scope, detector, opts) do
    Findings.scan(scope, detector, Map.put(opts, :coverage, fn _, _ -> {:ok, :pass} end))
  end
end
