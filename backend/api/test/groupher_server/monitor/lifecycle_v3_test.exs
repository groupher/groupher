defmodule GroupherServer.Test.Monitor.LifecycleV3Test do
  use ExUnit.Case, async: true
  alias GroupherServer.Monitor
  alias Monitor.Findings.{Lifecycle, Window}
  @policy %{step_seconds: 300, trigger_windows: 2, recovery_windows: 2, cooldown_seconds: 0}
  defp group(outcome) do
    %{
      source: "api",
      component: "query.analysis_trends_overview",
      reason: "slow_request",
      outcome: outcome,
      sample_count: 100
    }
  end

  defp window do
    {:ok, window} =
      Window.new(:global, %{from: ~U[2026-12-18 10:00:00Z], until: ~U[2026-12-18 10:05:00Z]})

    window
  end

  test "同窗口修订替换贡献，恢复反转从完整基线重算" do
    group = group(:recovered)
    key = Lifecycle.group_key(group)

    baseline = %{
      key => %{
        "active" => true,
        "recoveries" => 1,
        "hits" => 0,
        "until" => "2026-12-18T10:00:00Z"
      }
    }

    assert {:ok, first} = Lifecycle.advance(baseline, [group], window(), @policy)
    refute first[key].state["active"]
    assert {:ok, revised} = Lifecycle.advance(baseline, [group(:hit)], window(), @policy)
    assert revised[key].state["active"]
    assert revised[key].state["hits"] == 1
    assert {:ok, missing} = Lifecycle.advance(baseline, [], window(), @policy)
    assert missing[key].state["active"]
    assert missing[key].state["outcome"] == "insufficient"
  end

  test "同一检测器A明确恢复，消失的B保持活跃并独立标不足" do
    a = group(:recovered)
    b = %{a | component: "query.other"}
    state = %{"active" => true, "recoveries" => 0, "hits" => 1, "until" => "2026-12-18T10:00:00Z"}
    baseline = %{Lifecycle.group_key(a) => state, Lifecycle.group_key(b) => state}
    policy = %{@policy | recovery_windows: 1}
    assert {:ok, evaluated} = Lifecycle.advance(baseline, [a], window(), policy)
    refute evaluated[Lifecycle.group_key(a)].state["active"]
    assert evaluated[Lifecycle.group_key(b)].state["active"]
    assert evaluated[Lifecycle.group_key(b)].state["outcome"] == "insufficient"
  end

  test "两次同修订不追加次数，缺窗不拼接连续贡献" do
    group = group(:hit)
    key = Lifecycle.group_key(group)
    assert {:ok, first} = Lifecycle.advance(%{}, [group], window(), @policy)
    refute first[key].state["active"]
    assert {:ok, replay} = Lifecycle.advance(%{}, [group], window(), @policy)
    assert replay == first
    later = %{window() | until: ~U[2026-12-18 10:15:00Z]}
    assert {:ok, gap} = Lifecycle.advance(%{key => first[key].state}, [group], later, @policy)
    refute gap[key].state["active"]
    assert gap[key].state["hits"] == 1
  end

  test "冷却不阻止活跃更新，同窗修订不重复通知也不延长冷却" do
    policy = %{@policy | trigger_windows: 1, cooldown_seconds: 600}
    hit = group(:hit)
    key = Lifecycle.group_key(hit)
    w = window()
    assert {:ok, evaluated} = Lifecycle.advance(%{}, [hit], w, policy)
    assert {:ok, notified} = Lifecycle.notifications(evaluated, %{}, w, 1, policy)
    assert notified[key].state["notification_due"]
    current = %{key => notified[key].state}
    assert {:ok, revision} = Lifecycle.notifications(evaluated, current, w, 1, policy)
    refute revision[key].state["notification_due"]
    assert revision[key].state["cooldown_until"] == "2026-12-18T10:15:00Z"
    later = %{w | until: ~U[2026-12-18 10:10:00Z]}
    assert {:ok, updated} = Lifecycle.advance(current, [hit], later, policy)
    assert {:ok, cooling} = Lifecycle.notifications(updated, current, later, 1, policy)
    assert cooling[key].state["active"]
    refute cooling[key].state["notification_due"]
    assert {:ok, new_version} = Lifecycle.notifications(evaluated, current, w, 2, policy)
    assert new_version[key].state["notification_due"]
  end
end
