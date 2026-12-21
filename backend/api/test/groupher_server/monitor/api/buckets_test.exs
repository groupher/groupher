defmodule GroupherServer.Test.Monitor.API.BucketsTest do
  use GroupherServer.TestMate, async: false
  alias GroupherServer.Monitor
  alias Monitor.API.{Buckets, Measurement, Query}
  alias Monitor.API.Model.Request

  test "用户自然日的 23 小时 DST 边界按 UTC 半开区间分桶" do
    first = ~U[2026-03-07 05:00:00Z]
    middle = ~U[2026-03-08 05:00:00Z]
    last = ~U[2026-03-09 04:00:00Z]

    boundaries = [
      %{window_start: first, window_end: middle},
      %{window_start: middle, window_end: last}
    ]

    assert {:ok, buckets} = Buckets.normalize(boundaries, %{after: first, before: last})
    assert DateTime.diff(last, middle) == 23 * 3600
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)

    for at <- [first, DateTime.add(middle, -1), middle, DateTime.add(last, -1), last] do
      Repo.insert!(%Request{
        request_id: Ecto.UUID.generate(),
        community_id: community.id,
        environment: Monitor.Findings.Window.environment(),
        occurred_at: at,
        completed_at: at,
        status: 200,
        duration_ms: 0,
        execution_status: "succeeded"
      })
    end

    query =
      Query.scoped({:community, community.id}, :requests)
      |> Query.window(:requests, %{after: first, before: last})

    assert {:ok, %{0 => %{total: 2, duration_samples: 2}, 1 => %{total: 2, duration_samples: 2}}} =
             Measurement.request_buckets(query, buckets, 1)

    assert {:error, :invalid_api_buckets} =
             Buckets.normalize([%{}, %{}], %{after: first, before: last})

    assert {:error, :invalid_api_buckets} =
             Buckets.normalize([1, 2], %{after: first, before: last})

    assert {:error, :invalid_api_buckets} =
             Buckets.normalize([hd(boundaries), hd(boundaries)], %{after: first, before: last})
  end
end
