defmodule GroupherServer.Messaging.DeliveryDisclosureTest do
  use ExUnit.Case, async: true

  alias GroupherServer.Messaging
  alias Messaging.DeliverySchedule

  @key "2861ef726c5a4ed58870ca9dcb9ecc39"
  @identity {:email, "isolated-account", @key, 1}
  @public {41, 1, :public}
  @invalid %{mention: :invalid, interaction: :invalid, subscription: :invalid}

  test "有效、失效、缺证和过期项目同窗；只有有效项目冻结" do
    schedule = planned([1, 2, 3, 4, 5])

    assert {:ok, {schedule, claim}} =
             DeliverySchedule.claim(schedule, [1, 2, 3, 4, 5], "worker", 20, true)

    proofs = %{
      1 => proof(%{@invalid | mention: :eligible, subscription: :unresolved}),
      2 => proof(@invalid),
      3 => proof(%{@invalid | subscription: :unresolved}),
      5 => %{proof(%{@invalid | interaction: :eligible}) | revision: 0}
    }

    assert {:ok, {frozen, %{attempt: attempt, outcomes: outcomes}}} =
             freeze(schedule, claim, proofs)

    assert outcomes == %{
             1 => {:ok, :mention},
             2 => {:error, :invalid},
             3 => {:error, :deferred},
             4 => {:error, :deferred},
             5 => {:error, :deferred}
           }

    assert attempt.items == [1]
    assert attempt.message.body == "有人提及了你"
    assert frozen.items[2].eligibility == :invalid
    assert frozen.items[3].eligibility == :deferred
    assert {:error, :not_claimable} = DeliverySchedule.claim(frozen, [3], "sweep", 30, true)

    assert {:ok, confirmed} =
             DeliverySchedule.observe(frozen, {@identity, {:accepted, "receipt"}})

    # 补扫拿到最新证据，无须新首次命中；原包和原文案不重开。
    assert {:error, :frozen} = DeliverySchedule.plan(confirmed, 1, 2, @public, %{daily: 30})
    assert {:ok, recovered} = DeliverySchedule.plan(confirmed, 3, 2, @public, %{daily: 30})
    assert {:ok, {recovered, claim}} = DeliverySchedule.claim(recovered, [3], "sweep", 30, true)
    key = "0fda3f1c7359435895dc260bf9e53dbb"
    identity = {:email, "isolated-account", key, 1}
    recovered_proof = %{proof(%{@invalid | subscription: :eligible}) | revision: 2}

    assert {:ok, {recovered, %{attempt: %{items: [3]}}}} =
             DeliverySchedule.freeze_checked(recovered, claim, identity, "new-request", %{
               channel_enabled: true,
               now: 30,
               proofs: %{3 => recovered_proof}
             })

    assert recovered.attempts[{"isolated-account", @key}].message == attempt.message
  end

  test "未知提及不泄露，也不阻止合法互动；多理由只渲染一个" do
    schedule = planned([1, 2])
    assert {:ok, {schedule, claim}} = DeliverySchedule.claim(schedule, [1, 2], "worker", 20, true)

    proofs = %{
      1 => proof(%{mention: :unresolved, interaction: :eligible, subscription: :eligible}),
      2 => proof(%{mention: :eligible, interaction: :eligible, subscription: :eligible})
    }

    assert {:ok, {_frozen, %{attempt: attempt, outcomes: outcomes}}} =
             freeze(schedule, claim, proofs)

    assert outcomes == %{1 => {:ok, :interaction}, 2 => {:ok, :mention}}
    assert attempt.items == [1, 2]
    assert attempt.message.body == "你有新的互动\n有人提及了你"
  end

  test "全无可发时只退出领取，不生成空包或占用请求键" do
    schedule = planned([1, 2])
    assert {:ok, {schedule, claim}} = DeliverySchedule.claim(schedule, [1, 2], "worker", 20, true)

    assert {:ok, {parked, %{attempt: nil, outcomes: outcomes}}} =
             freeze(schedule, claim, %{1 => proof(@invalid)})

    assert parked.attempts == %{}
    assert outcomes == %{1 => {:error, :invalid}, 2 => {:error, :deferred}}
    assert {:error, :reconcile_only} = DeliverySchedule.start(parked, @identity, %{})
    assert {:error, :stale_claim} = freeze(parked, claim, %{})
  end

  test "私有项目与公开项目分包，冻结文案只包含通用提醒和不透明键" do
    schedule = planned([1])
    private_route = {41, 1, :private}
    assert {:ok, schedule} = DeliverySchedule.plan(schedule, 2, 1, private_route, %{daily: 20})
    assert {:error, :not_claimable} = DeliverySchedule.claim(schedule, [1, 2], "worker", 20, true)
    assert {:ok, {schedule, claim}} = DeliverySchedule.claim(schedule, [2], "worker", 20, true)

    private_proof =
      proof(%{mention: :eligible, interaction: :eligible, subscription: :eligible})
      |> Map.merge(%{
        title: "canary-private-title",
        preview: "canary-private-preview",
        community: "canary-private-community",
        actor: "canary-private-actor",
        url: "/canary-private-location",
        params: %{keyword: "canary-private-keyword"}
      })

    assert {:error, :invalid_request_key} =
             DeliverySchedule.freeze_checked(
               schedule,
               claim,
               {:email, "isolated-account", "canary-private-title", 1},
               "private-request",
               %{channel_enabled: true, now: 20, proofs: %{2 => private_proof}}
             )

    assert {:ok, {frozen, %{attempt: attempt}}} = freeze(schedule, claim, %{2 => private_proof})
    assert attempt.items == [2]

    assert attempt.message == %{
             request_key: @key,
             subject: "你在 Groupher 有新提醒",
             body: "你在 Groupher 有新提醒",
             reauthorize_path: "/inbox"
           }

    assert {:ok, {_state, started}} =
             DeliverySchedule.start(frozen, @identity, %{
               owner: "worker",
               routes: %{2 => private_route},
               request_ref: "frozen-request",
               continuity: %{2 => 1},
               channel_enabled: true,
               continuous_eligibility: true,
               first_call_valid: true
             })

    assert started.message == attempt.message
  end

  test "全局关闭后重开可保留 A/B/C；订阅渠道中断则仅 C" do
    schedule = planned([1, 2, 3])

    assert {:error, :not_claimable} =
             DeliverySchedule.claim(schedule, [1, 2, 3], "worker", 20, false)

    assert {:ok, {schedule, claim}} =
             DeliverySchedule.claim(schedule, [1, 2, 3], "worker", 20, true)

    eligible = proof(%{@invalid | subscription: :eligible})

    assert {:ok, {_frozen, %{attempt: %{items: [1, 2, 3]}}}} =
             freeze(schedule, claim, %{1 => eligible, 2 => eligible, 3 => eligible})

    assert {:ok, {_frozen, %{attempt: %{items: [3]}}}} =
             freeze(schedule, claim, %{1 => proof(@invalid), 2 => proof(@invalid), 3 => eligible})
  end

  defp planned(ids) do
    Enum.reduce(ids, %DeliverySchedule{}, fn id, schedule ->
      assert {:ok, planned} = DeliverySchedule.plan(schedule, id, 1, @public, %{daily: 20})
      planned
    end)
  end

  defp proof(reasons), do: %{revision: 1, reasons: reasons, continuity: 1}

  defp freeze(schedule, claim, proofs) do
    DeliverySchedule.freeze_checked(schedule, claim, @identity, "frozen-request", %{
      channel_enabled: true,
      now: 20,
      proofs: proofs
    })
  end
end
