defmodule GroupherServer.Messaging.DeliveryScheduleTest do
  use ExUnit.Case, async: true

  alias GroupherServer.Messaging
  alias Messaging.DeliverySchedule

  @route {41, 1, :public}
  @identity {:email, "account", "request-1", 1}

  test "周频已领取，迟到的即时依据重排同一项目，旧 Worker 不能冻结" do
    schedule = plan(%DeliverySchedule{}, 1, 1, %{weekly: 50})
    assert {:ok, {schedule, weekly}} = DeliverySchedule.claim(schedule, [1], "weekly", 50, true)

    schedule = plan(schedule, 1, 2, %{immediate: 51, daily: 52, weekly: 60})
    assert map_size(schedule.items) == 1
    assert {:error, :stale_claim} = freeze(schedule, weekly, @identity, 51)
    assert {:error, :stale_plan} = DeliverySchedule.plan(schedule, 1, 1, @route, %{weekly: 50})
    assert {:error, :not_claimable} = DeliverySchedule.claim(schedule, [1], "early", 50, true)

    assert {:ok, {schedule, immediate}} =
             DeliverySchedule.claim(schedule, [1], "immediate", 51, true)

    assert {:ok, {schedule, %{items: [1], owner: "immediate", state: :unknown}}} =
             freeze(schedule, immediate, @identity, 51)

    assert {:error, :not_claimable} = DeliverySchedule.claim(schedule, [1], "another", 51, true)
  end

  test "每日优先于每周，撤销即时后回到日频，无有效依据则取消" do
    schedule = plan(%DeliverySchedule{}, 1, 1, %{daily: 100, weekly: 50})
    assert {:error, :not_claimable} = DeliverySchedule.claim(schedule, [1], "week", 50, true)
    assert {:ok, {schedule, daily}} = DeliverySchedule.claim(schedule, [1], "day", 100, true)

    schedule = plan(schedule, 1, 2, %{immediate: 110})
    assert {:ok, {schedule, immediate}} = DeliverySchedule.claim(schedule, [1], "now", 110, true)

    schedule = plan(schedule, 1, 3, %{daily: 120})
    assert {:error, :stale_claim} = freeze(schedule, daily, @identity, 120)
    assert {:error, :stale_claim} = freeze(schedule, immediate, @identity, 120)
    assert {:ok, {schedule, day_again}} = DeliverySchedule.claim(schedule, [1], "day", 120, true)
    refute day_again == daily

    schedule = plan(schedule, 1, 4, %{})
    assert {:error, :stale_claim} = freeze(schedule, day_again, @identity, 120)

    assert {:error, :not_claimable} =
             DeliverySchedule.claim(schedule, [1], "cancelled", 130, true)

    assert {:error, :not_claimable} = DeliverySchedule.claim(schedule, [], "empty", 130, true)
  end

  test "到期汇总只合并相同窗口、目标和披露，即时不能组包" do
    schedule =
      %DeliverySchedule{}
      |> plan(1, 1, %{daily: 10})
      |> plan(2, 1, %{daily: 10})
      |> plan(3, 1, %{weekly: 10})
      |> plan(4, 1, %{daily: 10}, {41, 2, :public})
      |> plan(5, 1, %{daily: 10}, {41, 1, :private})
      |> plan(6, 1, %{daily: 11})
      |> plan(7, 1, %{immediate: 10})
      |> plan(8, 1, %{immediate: 10})

    for ids <- [[1, 1], [1, 3], [1, 4], [1, 5], [1, 6], [7, 8]] do
      assert {:error, :not_claimable} = DeliverySchedule.claim(schedule, ids, "worker", 11, true)
    end

    assert {:ok, {schedule, daily}} = DeliverySchedule.claim(schedule, [2, 1], "worker", 11, true)
    assert {:ok, {schedule, weekly}} = DeliverySchedule.claim(schedule, [3], "worker", 11, true)
    forged = %{daily | revisions: Map.merge(daily.revisions, weekly.revisions)}
    assert {:error, :stale_claim} = freeze(schedule, forged, @identity, 11)
    assert {:ok, {_schedule, %{items: [1, 2]}}} = freeze(schedule, daily, @identity, 11)
  end

  test "关闭渠道阻止领取、冻结和首次调用；重开保留合法项目" do
    schedule = plan(%DeliverySchedule{}, 1, 1, %{immediate: 10})
    assert {:error, :not_claimable} = DeliverySchedule.claim(schedule, [1], "worker", 10, false)
    assert {:ok, {schedule, claim}} = DeliverySchedule.claim(schedule, [1], "worker", 10, true)

    assert {:error, :stale_claim} = freeze(schedule, claim, @identity, 10, channel_enabled: false)
    assert {:error, :stale_claim} = freeze(schedule, claim, @identity, 10, revisions: %{})
    assert {:error, :invalid_attempt} = freeze(schedule, claim, @identity, 10, request_ref: nil)

    assert {:ok, {schedule, attempt}} = freeze(schedule, claim, @identity, 10)

    proof = proof(%{1 => @route})

    assert {:error, :reconcile_only} =
             DeliverySchedule.start(schedule, @identity, %{proof | channel_enabled: false})

    assert {:ok, {schedule, started}} = DeliverySchedule.start(schedule, @identity, proof)
    assert started == %{attempt | started: true}
    assert {:error, :reconcile_only} = DeliverySchedule.start(schedule, @identity, proof)
  end

  test "首次冻结前换址作废旧领取，冻结后任一地址修订变化整包零调用" do
    schedule =
      %DeliverySchedule{}
      |> plan(1, 1, %{daily: 10})
      |> plan(2, 1, %{daily: 10}, {41, 2, :public})

    assert {:ok, {schedule, old}} = DeliverySchedule.claim(schedule, [1], "worker", 10, true)
    route = {41, 2, :public}
    schedule = plan(schedule, 1, 2, %{daily: 10}, route)

    assert {:error, :stale_claim} = freeze(schedule, old, @identity, 10)
    assert {:error, :invalid_route} = DeliverySchedule.plan(schedule, 1, 3, @route, %{daily: 10})

    assert {:error, :invalid_route} =
             DeliverySchedule.plan(schedule, 1, 3, {42, 2, :public}, %{daily: 10})

    assert {:ok, {schedule, claim}} = DeliverySchedule.claim(schedule, [1, 2], "worker", 10, true)
    assert {:ok, {schedule, _attempt}} = freeze(schedule, claim, @identity, 10)

    assert {:error, :reconcile_only} =
             DeliverySchedule.start(
               schedule,
               @identity,
               proof(%{1 => {41, 3, :public}, 2 => route})
             )

    assert {:error, :reconcile_only} =
             DeliverySchedule.start(schedule, @identity, proof(%{2 => route}))

    assert {:error, :frozen} =
             DeliverySchedule.plan(schedule, 1, 3, {41, 3, :public}, %{daily: 11})
  end

  test "断连或调用前崩溃保持原包归属，独立项目可继续" do
    schedule =
      %DeliverySchedule{}
      |> plan(1, 1, %{daily: 10})
      |> plan(2, 1, %{daily: 10})
      |> plan(3, 1, %{daily: 10})

    assert {:ok, {schedule, claim}} = DeliverySchedule.claim(schedule, [1, 2], "worker", 10, true)
    assert {:ok, {frozen, attempt}} = freeze(schedule, claim, @identity, 10)
    assert {:ok, ^frozen} = DeliverySchedule.observe(frozen, {@identity, :not_found})
    assert {:error, :frozen} = DeliverySchedule.plan(frozen, 2, 2, @route, %{weekly: 20})

    proof = proof(%{1 => @route, 2 => @route})

    assert {:error, :reconcile_only} =
             DeliverySchedule.start(frozen, @identity, %{proof | first_call_valid: false})

    assert {:error, :reconcile_only} =
             DeliverySchedule.start(frozen, @identity, %{proof | owner: "replacement"})

    assert {:ok, {started, _attempt}} = DeliverySchedule.start(frozen, @identity, proof)
    assert {:ok, unknown} = DeliverySchedule.observe(started, {@identity, :response_lost})
    assert {:ok, ^unknown} = DeliverySchedule.observe(unknown, {@identity, :not_found})
    assert {:error, :reconcile_only} = DeliverySchedule.start(unknown, @identity, proof)
    assert {:error, :not_claimable} = DeliverySchedule.claim(unknown, [2, 3], "next", 20, true)

    assert %{items: [1, 2], request_ref: ref, outcome: :response_lost} =
             unknown.attempts[{"account", "request-1"}]

    assert ref == attempt.request_ref

    assert {:ok, {unknown, other}} = DeliverySchedule.claim(unknown, [3], "next", 20, true)
    assert {:error, :stale_claim} = freeze(unknown, other, put_elem(@identity, 3, 2), 20)

    assert {:ok, {_schedule, %{items: [3]}}} =
             freeze(unknown, other, {:email, "account", "request-2", 1}, 20)
  end

  defp plan(schedule, id, revision, due, route \\ @route) do
    assert {:ok, schedule} = DeliverySchedule.plan(schedule, id, revision, route, due)
    schedule
  end

  defp freeze(schedule, claim, identity, now, overrides \\ []) do
    {request_ref, overrides} = Keyword.pop(overrides, :request_ref, "opaque-request")
    current = %{channel_enabled: true, revisions: claim.revisions, now: now}

    DeliverySchedule.freeze(
      schedule,
      claim,
      identity,
      request_ref,
      Map.merge(current, Map.new(overrides))
    )
  end

  defp proof(routes) do
    %{
      owner: "worker",
      routes: routes,
      request_ref: "opaque-request",
      continuity: %{},
      channel_enabled: true,
      continuous_eligibility: true,
      first_call_valid: true
    }
  end
end
