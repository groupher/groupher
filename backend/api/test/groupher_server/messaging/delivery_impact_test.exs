defmodule GroupherServer.Messaging.DeliveryImpactTest do
  use ExUnit.Case, async: true

  alias GroupherServer.Messaging
  alias Messaging.{Attribution, DeliverySchedule}

  @now 20
  @route {41, 1, :public}
  @identity {:email, "isolated-account", "2861ef726c5a4ed58870ca9dcb9ecc39", 1}
  @outside_identity {:email, "isolated-account", "0fda3f1c7359435895dc260bf9e53dbb", 1}
  @keys [
    "c7c53c9f5a164ce4bc43b44c9cc9fab1",
    "02cc81a749ad435d8d67f604dab864ea",
    "d30808c82a614f9da6f08a78972d4599"
  ]
  @request "frozen-request"
  @invalid %{mention: :invalid, interaction: :invalid, subscription: :invalid}
  @subscription %{@invalid | subscription: :eligible}

  @email_only %{role: :proven, authorized: true, revoked: false, inbox: nil, email: {2, 2}}
  @history %{
    shape: nil,
    withdrawn: false,
    display: nil,
    read: false,
    confirmed: MapSet.new(),
    pending: false,
    inbox_pending: false,
    email_pending: false,
    email: false,
    delta: %{mention: 0, notification: 0}
  }
  @fixture_ids %{
    {:bob, :x, :p1} => 501,
    {:bob, :y, :p1} => 502,
    {:bob, :shared, :p1} => 503
  }

  setup do
    ledger = start_supervised!({Agent, fn -> [] end})
    %{ledger: ledger}
  end

  for count <- [10, 50, 100] do
    test "#{count} 项：非法候选、冻结前剔除和冻结后单项撤权的影响范围", %{ledger: ledger} do
      count = unquote(count)
      ids = Enum.to_list(1..count)
      outside = count + 1
      schedule = plan(ids, :daily) |> plan_item(outside, :daily, {42, 1, :public})

      for illegal <- [[1 | ids], ids ++ [outside], ids ++ [outside + 1]] do
        assert {:error, :not_claimable} =
                 DeliverySchedule.claim(schedule, illegal, "worker", @now, true)
      end

      {claimed, claim} = claim(schedule, ids)

      # 直接修改领取凭据也不能混入其他目标或未领取的项目。
      {claimed, other} = claim(claimed, [outside])
      mixed = %{claim | revisions: Map.merge(claim.revisions, other.revisions)}

      assert {:error, :stale_claim} =
               freeze(claimed, mixed, @identity, proofs(ids ++ [outside]))

      rejected = %{revision: 1, continuity: 2, reasons: @invalid}

      assert {:ok, {trimmed, %{attempt: trimmed_attempt, outcomes: outcomes}}} =
               freeze(claimed, claim, @identity, Map.put(proofs(ids), 1, rejected))

      healthy = Enum.to_list(2..count)
      assert outcomes[1] == {:error, :invalid}
      assert owners(trimmed, @identity) == healthy
      assert trimmed_attempt.items == healthy
      trimmed_ledger = start_supervised!({Agent, fn -> [] end}, id: :before_freeze)

      assert {:ok, trimmed} =
               submit(trimmed, trimmed_attempt, start_proof(healthy), trimmed_ledger)

      assert Map.fetch!(trimmed.attempts, key(@identity)).started
      assert calls(trimmed_ledger) == [key(@identity)]

      # 在另一条执行序列中，撤权发生于原整包冻结之后，不能拆发健康项目。
      assert {:ok, {frozen, %{attempt: whole}}} = freeze(claimed, claim, @identity, proofs(ids))
      changed = %{start_proof(ids) | continuity: %{whole.continuity | 1 => 2}}
      assert {:error, :reconcile_only} = submit(frozen, whole, changed, ledger)
      assert {:ok, ^frozen} = DeliverySchedule.observe(frozen, {@identity, :not_found})
      assert owners(frozen, @identity) == ids
      assert calls(ledger) == []

      assert {:error, :not_claimable} =
               DeliverySchedule.claim(frozen, healthy, "worker", @now, true)

      assert {:ok, {independent, %{attempt: next}}} =
               freeze(frozen, other, @outside_identity, proofs([outside]))

      assert {:ok, independent} =
               submit(independent, next, start_proof([outside], {42, 1, :public}), ledger)

      assert calls(ledger) == [key(@outside_identity)]
      assert owners(independent, @identity) == ids
      assert Map.fetch!(independent.attempts, key(@identity)) == whole
    end

    test "#{count} 项：断连和单项撤权期间原包保持未知，独立包受理且仅按原键结清", %{ledger: ledger} do
      count = unquote(count)
      ids = Enum.to_list(1..count)
      outside = count + 1
      schedule = plan(ids ++ [outside], :daily)
      {schedule, claim} = claim(schedule, ids)

      assert {:ok, {frozen, %{attempt: attempt}}} =
               freeze(schedule, claim, @identity, proofs(ids))

      assert {:ok, started} = submit(frozen, attempt, start_proof(ids), ledger)
      assert {:ok, ambiguous} = DeliverySchedule.observe(started, {@identity, :response_lost})
      changed = %{start_proof(ids) | continuity: %{attempt.continuity | count => 2}}
      assert {:error, :reconcile_only} = submit(ambiguous, attempt, changed, ledger)
      assert {:error, :reconcile_only} = submit(ambiguous, attempt, start_proof(ids), ledger)
      assert {:ok, ^ambiguous} = DeliverySchedule.observe(ambiguous, {@identity, :not_found})

      assert {:error, :frozen} = DeliverySchedule.plan(ambiguous, count, 2, @route, %{weekly: 30})

      assert {:error, :not_claimable} =
               DeliverySchedule.claim(ambiguous, [count - 1, outside], "worker", @now, true)

      {ambiguous, independent} = claim(ambiguous, [outside])

      assert {:ok, {ambiguous, %{attempt: next}}} =
               freeze(ambiguous, independent, @outside_identity, proofs([outside]))

      assert {:ok, ambiguous} = submit(ambiguous, next, start_proof([outside]), ledger)

      assert {:ok, settled_next} =
               DeliverySchedule.observe(
                 ambiguous,
                 {@outside_identity, lookup(ledger, @outside_identity)}
               )

      assert Map.fetch!(settled_next.attempts, key(@identity)).state == :unknown
      assert owners(settled_next, @identity) == ids
      assert calls(ledger) == [key(@identity), key(@outside_identity)]

      assert {:ok, confirmed} =
               DeliverySchedule.observe(settled_next, {@identity, lookup(ledger, @identity)})

      assert %{state: :confirmed, items: ^ids} = Map.fetch!(confirmed.attempts, key(@identity))

      assert %{state: :confirmed, items: [^outside]} =
               Map.fetch!(confirmed.attempts, key(@outside_identity))
    end
  end

  test "共享 Doc 的 X、Y 和共享触发在双向到达及重放后按 2/2/3 项受理，包数独立" do
    for {scope, expected} <- [
          x: %{501 => :mention, 502 => :subscription},
          y: %{501 => :subscription, 502 => :mention},
          shared: %{501 => :subscription, 502 => :subscription, 503 => :mention}
        ],
        order <- [[:x, :direct, :y, :x], [:y, :x, :direct, :direct]],
        frequency <- [:daily, :immediate] do
      ledger = start_supervised!({Agent, fn -> [] end}, id: {scope, order, frequency})
      candidates = doc_candidates(scope, order)
      ids = Map.keys(candidates) |> Enum.sort()
      expected_ids = Map.keys(expected) |> Enum.sort()
      assert ids == expected_ids
      groups = if frequency == :daily, do: [ids], else: Enum.map(ids, &[&1])
      schedule = plan(ids, frequency)

      settled =
        groups
        |> Enum.with_index()
        |> Enum.reduce(schedule, fn {group, index}, state ->
          identity = put_elem(@identity, 2, Enum.fetch!(@keys, index))
          {state, claim} = claim(state, group)

          assert {:ok, {state, %{attempt: attempt, outcomes: outcomes}}} =
                   freeze(state, claim, identity, candidates)

          assert outcomes == Map.new(group, &{&1, {:ok, Map.fetch!(expected, &1)}})
          assert {:ok, state} = submit(state, attempt, start_proof(group), ledger)

          assert {:ok, state} =
                   DeliverySchedule.observe(state, {identity, lookup(ledger, identity)})

          state
        end)

      items =
        Enum.flat_map(settled.attempts, fn {_, attempt} ->
          assert attempt.state == :confirmed
          attempt.items
        end)

      assert Enum.sort(items) == expected_ids
      expected_packages = if frequency == :daily, do: 1, else: map_size(expected)
      assert map_size(settled.attempts) == expected_packages
      assert length(calls(ledger)) == expected_packages
    end
  end

  defp owners(schedule, identity) do
    for {id, %{attempt: ^identity}} <- Enum.sort(schedule.items), do: id
  end

  defp doc_candidates(scope, order) do
    order
    |> Enum.reduce(%{}, fn source, rows ->
      {notice, reason} = doc_reason(source, scope)
      Map.update(rows, notice, %{reason => @email_only}, &Map.put(&1, reason, @email_only))
    end)
    |> Map.new(fn {notice, reasons} ->
      assert {:ok, %{email: true, display: nil}} =
               Attribution.decide(reasons, @history, :visible, false)

      allowed =
        Enum.reduce(reasons, @invalid, fn {{type, _instance} = reason, evidence}, status ->
          assert {:ok, %{email: true}} =
                   Attribution.decide(%{reason => evidence}, @history, :visible, false)

          Map.replace!(status, type, :eligible)
        end)

      {Map.fetch!(@fixture_ids, notice), %{revision: 1, continuity: 1, reasons: allowed}}
    end)
  end

  defp doc_reason(:direct, scope) do
    assert {:ok, reason} =
             Attribution.mention_identity(%{
               source: :doc,
               target: {:user, :bob},
               reference_type: :inline_mention,
               author: :alice,
               mention_instance: :mention_instance,
               scope: scope,
               occurrence: :p1,
               confirmed: true
             })

    reason
  end

  defp doc_reason(binding, _scope) do
    assert {:ok, notice} = Attribution.notice_key(:bob, binding, :p1)
    {notice, {:subscription, binding}}
  end

  defp plan(ids, frequency) do
    Enum.reduce(ids, %DeliverySchedule{}, &plan_item(&2, &1, frequency, @route))
  end

  defp plan_item(schedule, id, frequency, route) do
    assert {:ok, updated} = DeliverySchedule.plan(schedule, id, 1, route, %{frequency => @now})
    updated
  end

  defp claim(schedule, ids) do
    assert {:ok, result} = DeliverySchedule.claim(schedule, ids, "worker", @now, true)
    result
  end

  defp freeze(schedule, claim, identity, proofs) do
    DeliverySchedule.freeze_checked(schedule, claim, identity, @request, %{
      channel_enabled: true,
      now: @now,
      proofs: proofs
    })
  end

  defp start_proof(ids, route \\ @route) do
    %{
      owner: "worker",
      request_ref: @request,
      routes: Map.new(ids, &{&1, route}),
      continuity: Map.new(ids, &{&1, 1}),
      channel_enabled: true,
      continuous_eligibility: true,
      first_call_valid: true
    }
  end

  defp proofs(ids), do: Map.new(ids, &{&1, %{revision: 1, continuity: 1, reasons: @subscription}})

  defp submit(schedule, attempt, evidence, ledger) do
    case DeliverySchedule.start(schedule, attempt.identity, evidence) do
      {:ok, {updated, started}} ->
        # 供应商账本只收到不透明请求键；不替应用去重，也不接触项目身份。
        Agent.update(ledger, &[{elem(started.identity, 1), started.message.request_key} | &1])
        {:ok, updated}

      {:error, _} = error ->
        error
    end
  end

  defp calls(ledger), do: Agent.get(ledger, &Enum.reverse/1)

  defp lookup(ledger, identity) do
    if key(identity) in calls(ledger), do: {:accepted, "receipt"}, else: :not_found
  end

  defp key({:email, account, request_key, _generation}), do: {account, request_key}
end
