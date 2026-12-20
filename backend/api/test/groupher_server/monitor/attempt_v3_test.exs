defmodule GroupherServer.Test.Monitor.AttemptV3Test do
  use GroupherServer.TestMate, async: false
  alias GroupherServer.Monitor
  alias Monitor.Findings.{Attempt, Workflow, Window}
  alias Monitor.Findings.Model.DetectorState

  defp window(stop) do
    {:ok, window} = Window.new(:global, %{from: DateTime.add(stop, -300), until: stop})
    window
  end

  defp result do
    %{
      groups: [],
      validity: :insufficient,
      sample_count: 0,
      policy: %{step_seconds: 300, trigger_windows: 1, recovery_windows: 1, cooldown_seconds: 60}
    }
  end

  test "新窗口成功后旧失败不覆盖，旧窗口新版本也不倒退" do
    detector = "attempt-test-" <> Ecto.UUID.generate()
    a = window(~U[2026-12-18 10:00:00Z])
    b = window(~U[2026-12-18 10:05:00Z])
    assert {:ok, old} = Attempt.begin(a, detector, 1)
    assert {:ok, new} = Attempt.begin(b, detector, 1)
    assert {:ok, %{result: :applied}} = Workflow.publish(b, detector, 1, result(), new)
    assert {:ok, :recorded} = Attempt.fail(old, "query_failed")
    state = Repo.get!(DetectorState, old.id)
    assert state.attempt_status == "succeeded"
    assert state.completed_until == b.until
    assert {:ok, :stale} = Attempt.begin(a, detector, 2)
    assert {:ok, :stale} = Attempt.begin(b, detector, 1)
  end

  test "清理尚未运行的超期尝试不能发布，失败独立保存且新身份可重试" do
    detector = "attempt-test-" <> Ecto.UUID.generate()
    w = window(~U[2026-12-18 10:00:00Z])
    assert {:ok, attempt} = Attempt.begin(w, detector, 1)
    attempt |> Ecto.Changeset.change(attempt_deadline: ~U[2001-01-01 00:00:00Z]) |> Repo.update!()

    assert {:error, :detector_attempt_expired} =
             Workflow.publish(w, detector, 1, result(), attempt)

    state = Repo.get!(DetectorState, attempt.id)
    assert state.attempt_status == "expired"
    assert state.completed_until == nil
    assert {:ok, retry} = Attempt.begin(w, detector, 1)
    refute retry.attempt_id == attempt.attempt_id
    assert {:ok, %{result: :applied}} = Workflow.publish(w, detector, 1, result(), retry)
  end
end
