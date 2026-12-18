defmodule GroupherServer.Test.Monitor.McpProducerHealthTest do
  use ExUnit.Case, async: true
  alias GroupherServer.Monitor
  alias Monitor.Mcp.ProducerHealth

  test "失败前沿阻止后续窗口，而更早已确认窗口仍可核验" do
    now = DateTime.utc_now() |> DateTime.truncate(:millisecond)
    started = DateTime.add(now, -3600)
    frontier = DateTime.add(now, -600)
    report = payload(started, frontier, now)
    assert {:ok, %{verified: true} = verified} = ProducerHealth.validate(report, now)
    refute Map.has_key?(verified, :failed_count)
    assert {:ok, :complete} = ProducerHealth.qualify(verified, started, frontier)
    assert {:ok, :producer_delivery_failed} = ProducerHealth.qualify(verified, frontier, now)

    assert {:ok, :producer_coverage_started_late} =
             ProducerHealth.qualify(verified, DateTime.add(started, -1), frontier)
  end

  test "伪正常、陈旧读取、不守恒及倒置前沿都保持未知" do
    now = DateTime.utc_now() |> DateTime.truncate(:millisecond)
    report = payload(DateTime.add(now, -3600), DateTime.add(now, -600), now)

    for invalid <- [
          Map.put(report, "state", "healthy"),
          Map.put(report, "started_count", 0),
          Map.put(report, "confirmed_until", DateTime.to_iso8601(DateTime.add(now, 10))),
          Map.put(report, "observed_at", DateTime.to_iso8601(DateTime.add(now, -60)))
        ] do
      assert {:ok, %{verified: false, reason: :producer_protocol_invalid}} =
               ProducerHealth.validate(invalid, now)
    end
  end

  defp payload(started, frontier, now) do
    %{
      "protocol_version" => 1,
      "producer_id" => Ecto.UUID.generate(),
      "started_at" => DateTime.to_iso8601(started),
      "observed_at" => DateTime.to_iso8601(now),
      "confirmed_until" => DateTime.to_iso8601(frontier),
      "state" => "failed",
      "pending_count" => 0,
      "failed_count" => 1,
      "started_count" => 2,
      "acknowledged_count" => 1
    }
  end
end
