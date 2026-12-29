defmodule GroupherServer.Messaging.DeliveryAttemptTest do
  use ExUnit.Case, async: true

  alias GroupherServer.Messaging
  alias Messaging.DeliveryAttempt

  defmodule Provider do
    # 独立账本：不读取应用状态，也不替应用去重。任何误发都能被计数。
    def submit(provider, identity, reply) do
      Agent.get_and_update(provider, fn ledger ->
        reply = if MapSet.member?(ledger.closed, identity), do: :permanent_rejection, else: reply
        accepted = {:accepted, "receipt-#{ledger.calls + 1}"}

        {response, receipts} =
          case reply do
            :accept ->
              {accepted, Map.put(ledger.receipts, identity, accepted)}

            :accept_then_disconnect ->
              {:response_lost, Map.put(ledger.receipts, identity, accepted)}

            rejection ->
              {rejection, ledger.receipts}
          end

        {response, %{ledger | calls: ledger.calls + 1, receipts: receipts}}
      end)
    end

    def lookup(provider, identity) do
      Agent.get(provider, &Map.get(&1.receipts, identity, :not_found))
    end

    def close(provider, identity) do
      Agent.get_and_update(provider, fn ledger ->
        case Map.fetch(ledger.receipts, identity) do
          {:ok, accepted} ->
            {accepted, ledger}

          :error ->
            {{:never_accepted, :key_permanently_closed},
             %{ledger | closed: MapSet.put(ledger.closed, identity)}}
        end
      end)
    end
  end

  setup do
    provider =
      start_supervised!(
        {Agent, fn -> %{calls: 0, receipts: %{}, closed: MapSet.new()} end},
        id: :provider
      )

    attempt = %DeliveryAttempt{
      identity: {:email, "test-account", "opaque-key", 1},
      items: [1, 2],
      owner: "original",
      request_ref: "frozen-request"
    }

    store = start_supervised!({Agent, fn -> attempt end}, id: :attempt)

    evidence = %{
      identity: attempt.identity,
      owner: attempt.owner,
      request_ref: attempt.request_ref,
      items: attempt.items,
      channel_enabled: true,
      continuous_eligibility: true,
      first_call_valid: true
    }

    %{provider: provider, store: store, evidence: evidence, attempt: attempt}
  end

  test "受理后断连，查无记录不解冻；人工与旧执行者都不重发", ctx do
    assert {:ok, %{state: :unknown}} = reconcile(ctx, :not_found)
    assert {:error, :reconcile_only} = run(ctx, %{ctx.evidence | owner: "takeover"})
    assert calls(ctx) == 0

    assert {:ok, :response_lost} = run(ctx, ctx.evidence, :accept_then_disconnect)
    assert {:ok, %{state: :unknown, items: [1, 2]}} = reconcile(ctx, :response_lost)
    assert {:ok, %{state: :unknown, items: [1, 2]}} = reconcile(ctx, :not_found)

    assert [:blocked, :blocked] ==
             ["original", "operator"]
             |> Task.async_stream(fn owner ->
               assert {:error, :reconcile_only} = run(ctx, %{ctx.evidence | owner: owner})
               :blocked
             end)
             |> Enum.map(fn {:ok, result} -> result end)

    assert {:ok, %{state: :confirmed, items: [1, 2]}} = query(ctx)

    assert {:ok, %{state: :confirmed, outcome: :accepted}} =
             reconcile(ctx, :permanent_rejection)

    assert calls(ctx) == 1
  end

  test "供应商成功响应后本地确认丢失，恢复只能按原请求查证", ctx do
    assert {:ok, {:accepted, "receipt-1"}} = run(ctx, ctx.evidence)
    assert %{state: :unknown, started: true, outcome: nil} = Agent.get(ctx.store, & &1)

    assert {:error, :reconcile_only} = run(ctx, ctx.evidence)
    assert {:ok, confirmed} = query(ctx)
    assert confirmed.state == :confirmed
    assert {:ok, ^confirmed} = query(ctx)
    assert calls(ctx) == 1
  end

  test "并发领取同一首次机会最多一次调用", ctx do
    results =
      1..2
      |> Task.async_stream(fn _ -> run(ctx, ctx.evidence) end)
      |> Enum.map(fn {:ok, result} -> result end)

    assert {:error, :reconcile_only} in results
    assert {:ok, {:accepted, "receipt-1"}} in results
    assert calls(ctx) == 1
  end

  test "冻结后的失权、换址、子包与超期令首次调用为零", ctx do
    for evidence <- [
          %{ctx.evidence | continuous_eligibility: false},
          %{ctx.evidence | channel_enabled: false},
          %{ctx.evidence | request_ref: "changed-target"},
          %{ctx.evidence | items: [2]},
          %{ctx.evidence | first_call_valid: false},
          %{ctx.evidence | identity: put_elem(ctx.attempt.identity, 3, 2)},
          Map.drop(ctx.evidence, [:channel_enabled]),
          Map.drop(ctx.evidence, [:continuous_eligibility]),
          Map.drop(ctx.evidence, [:first_call_valid])
        ] do
      assert {:error, :reconcile_only} = run(ctx, evidence)
    end

    assert {:ok, %{state: :unknown, items: [1, 2]}} = query(ctx)
    assert calls(ctx) == 0
  end

  test "非法冻结字段即使在证明中原样匹配也拒绝领取", ctx do
    for {field, value} <- [
          items: nil,
          items: :all,
          items: [],
          items: [1 | 2],
          items: [1, 1],
          items: [1, 0],
          items: [1, "2"],
          owner: nil,
          owner: "",
          owner: " ",
          request_ref: nil,
          request_ref: "",
          request_ref: "new@example.test",
          identity: nil,
          identity: {:push, "test-account", "opaque-key", 1},
          identity: {:email, nil, "opaque-key", 1},
          identity: {:email, "test-account", "", 1},
          identity: {:email, "test-account", "opaque-key", 0}
        ] do
      attempt = Map.replace!(ctx.attempt, field, value)
      evidence = Map.replace!(ctx.evidence, field, value)
      Agent.update(ctx.store, fn _ -> attempt end)
      assert {:error, :reconcile_only} = run(ctx, evidence)
    end

    assert calls(ctx) == 0

    assert {:error, :attempt_mismatch} =
             DeliveryAttempt.observe(%{ctx.attempt | identity: nil}, {nil, :not_found})
  end

  test "恢复后未见领取，仍可用独立供应商账本确认；不保留回执", ctx do
    assert {:ok, {:accepted, receipt}} = run(ctx, ctx.evidence)
    Agent.update(ctx.store, fn _ -> ctx.attempt end)

    for unsafe_receipt <- [" ", "private@example.test", String.duplicate("x", 129), nil] do
      assert {:ok, %{state: :unknown, started: false, outcome: :unclassified} = updated} =
               reconcile(ctx, {:accepted, unsafe_receipt})

      refute inspect(updated) =~ "private@example.test"
    end

    assert {:ok, %{state: :confirmed, started: false, outcome: :accepted} = confirmed} =
             query(ctx)

    refute inspect(confirmed) =~ receipt
    assert {:error, :reconcile_only} = run(ctx, ctx.evidence)
    assert calls(ctx) == 1
  end

  for rejection <- [{:rate_limited, 60}, :permanent_rejection, :credentials_expired] do
    test "分类 #{inspect(rejection)}，原包只对账，独立请求仍可受理", ctx do
      rejection = unquote(Macro.escape(rejection))
      assert {:ok, ^rejection} = run(ctx, ctx.evidence, rejection)
      assert {:ok, %{state: :unknown, outcome: ^rejection}} = reconcile(ctx, rejection)
      assert {:error, :reconcile_only} = run(ctx, ctx.evidence)
      assert calls(ctx) == 1

      other = %{ctx.attempt | identity: {:email, "test-account", "new-key", 1}, items: [3]}
      store = start_supervised!({Agent, fn -> other end}, id: :independent_attempt)
      other_ctx = %{ctx | store: store, attempt: other}

      other_evidence = %{ctx.evidence | identity: other.identity, items: [3]}
      assert {:ok, {:accepted, "receipt-2"}} = run(other_ctx, other_evidence)
      assert {:ok, %{state: :confirmed, items: [3]}} = query(other_ctx)
      assert {:ok, %{state: :unknown, items: [1, 2]}} = query(ctx)
    end
  end

  test "未永久封键不释放，其他渠道或代次的证据不适用", ctx do
    assert {:ok, %{outcome: :unclassified}} = reconcile(ctx, {:unexpected_error, "private data"})
    assert {:ok, %{state: :unknown}} = reconcile(ctx, :permanent_rejection)
    sealed = Provider.close(ctx.provider, ctx.attempt.identity)
    assert sealed == {:never_accepted, :key_permanently_closed}

    for identity <- [
          {:push, "test-account", "opaque-key", 1},
          {:email, "other-account", "opaque-key", 1},
          {:email, "test-account", "other-key", 1},
          {:email, "test-account", "opaque-key", 2}
        ] do
      assert {:error, :attempt_mismatch} = observe(ctx, {identity, sealed})
    end

    assert {:ok, %{state: :released}} = reconcile(ctx, sealed)
    assert {:error, :reconcile_only} = run(ctx, ctx.evidence)
    assert calls(ctx) == 0
  end

  defp run(ctx, evidence, reply \\ :accept) do
    claim =
      Agent.get_and_update(ctx.store, fn attempt ->
        case DeliveryAttempt.start(attempt, evidence) do
          {:ok, claimed} -> {{:ok, claimed}, claimed}
          {:error, _} = error -> {error, attempt}
        end
      end)

    case claim do
      {:ok, claimed} -> {:ok, Provider.submit(ctx.provider, claimed.identity, reply)}
      {:error, _} = error -> error
    end
  end

  defp calls(ctx), do: Agent.get(ctx.provider, & &1.calls)
  defp query(ctx), do: reconcile(ctx, Provider.lookup(ctx.provider, ctx.attempt.identity))
  defp reconcile(ctx, result), do: observe(ctx, {ctx.attempt.identity, result})

  defp observe(ctx, event) do
    Agent.get_and_update(ctx.store, fn attempt ->
      case DeliveryAttempt.observe(attempt, event) do
        {:ok, updated} -> {{:ok, updated}, updated}
        {:error, _} = error -> {error, attempt}
      end
    end)
  end
end
