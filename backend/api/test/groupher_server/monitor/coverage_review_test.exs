defmodule GroupherServer.Test.Monitor.CoverageReviewTest do
  use ExUnit.Case, async: false
  alias GroupherServer.Monitor
  alias Monitor.API.Coverage

  test "健康历史截断原因能通过公开GraphQL枚举序列化" do
    type = Absinthe.Schema.lookup_type(GroupherServerWeb.Schema, :api_metric_reason)

    assert Absinthe.Type.Enum.serialize(type, :health_history_truncated) ==
             "HEALTH_HISTORY_TRUNCATED"
  end

  test "未来故障不污染历史窗口，旧故障不能被新故障覆盖" do
    from = ~U[2026-12-15 00:00:00Z]
    until = DateTime.add(from, 3600)
    failure = DateTime.add(until, 10)

    snapshot = %{
      visible_until: DateTime.add(until, 86400),
      retained_after: DateTime.add(from, -86400)
    }

    signals = %{
      local: %{
        state: :observed,
        observed_since: DateTime.add(from, -60),
        last_failure_at: failure
      },
      attribution_failure_at: nil,
      verified: true,
      report_scope: :node,
      topology_reason: nil
    }

    assert {:ok, %{supported: true}} = Coverage.assess(signals, from, until, snapshot)

    signals =
      Map.update!(signals, :local, &Map.put(&1, :failure_times, [DateTime.add(from, 1), failure]))

    assert {:ok, %{supported: false, reasons: reasons}} =
             Coverage.assess(signals, from, until, snapshot)

    assert :collection_failed in reasons
  end

  test "健康历史截断保留未知，未知归属故障也遵守半开窗口" do
    from = ~U[2026-12-15 00:00:00Z]
    until = DateTime.add(from, 3600)

    snapshot = %{
      visible_until: DateTime.add(until, 86400),
      retained_after: DateTime.add(from, -86400)
    }

    signals = %{
      local: %{state: :observed, observed_since: DateTime.add(from, -60), last_failure_at: nil},
      attribution_failure_at: until,
      verified: true,
      report_scope: :node,
      topology_reason: nil
    }

    assert {:ok, %{supported: true}} = Coverage.assess(signals, from, until, snapshot)
    truncated = Map.update!(signals, :local, &Map.put(&1, :failure_history_after, from))

    assert {:ok, %{supported: false, reasons: reasons}} =
             Coverage.assess(truncated, from, until, snapshot)

    assert :health_history_truncated in reasons
    unknown = Map.put(signals, :attribution_failure_times, [DateTime.add(from, 1), until])

    assert {:ok, %{supported: false, reasons: reasons}} =
             Coverage.assess(unknown, from, until, snapshot)

    assert :attribution_unavailable in reasons
  end
end
