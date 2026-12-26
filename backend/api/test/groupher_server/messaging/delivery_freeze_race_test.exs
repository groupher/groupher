defmodule GroupherServer.Messaging.DeliveryFreezeRaceTest do
  use ExUnit.Case, async: true

  alias GroupherServer.Messaging
  alias Messaging.DeliverySchedule

  @identity {:email, "isolated-account", "2861ef726c5a4ed58870ca9dcb9ecc39", 1}
  @request "frozen-request"
  @route {41, 1, :public}
  @eligible %{mention: :invalid, interaction: :invalid, subscription: :eligible}
  @invalid %{@eligible | subscription: :invalid}

  setup do
    schedule =
      Enum.reduce([1, 2], %DeliverySchedule{}, fn id, schedule ->
        assert {:ok, updated} = DeliverySchedule.plan(schedule, id, 1, @route, %{daily: 20})
        updated
      end)

    assert {:ok, {schedule, claim}} =
             DeliverySchedule.claim(schedule, [1, 2], "original", 20, true)

    state = %{
      schedule: schedule,
      proofs: Map.new([1, 2], &{&1, %{revision: 1, continuity: 1, reasons: @eligible}}),
      routes: %{1 => @route, 2 => @route},
      channel_enabled: true,
      now: 20
    }

    store = start_supervised!({Agent, fn -> state end}, id: :schedule)
    provider = start_supervised!({Agent, fn -> [] end}, id: :provider)
    %{store: store, provider: provider, claim: claim}
  end

  for {change, expected} <- [unsubscribe: :invalid, revoke: :deferred] do
    test "#{change} 先于冻结提交，旧依据不能进入请求", ctx do
      change = unquote(change)
      worker = paused(fn -> freeze(ctx) end)

      update(ctx, &interrupt(&1, change))

      assert {:ok, %{attempt: %{items: [2]}, outcomes: outcomes}} = resume(worker)
      assert outcomes[1] == {:error, unquote(expected)}
      assert calls(ctx) == []
    end
  end

  for {change, restored_route} <- [
        unsubscribe: @route,
        revoke: @route,
        change_disclosure: @route,
        change_address: {41, 3, :public}
      ] do
    test "#{change} 中断后即使当前状态恢复，暂停执行者也不能用旧包", ctx do
      change = unquote(change)
      assert {:ok, %{attempt: attempt}} = freeze(ctx)
      assert attempt.continuity == %{1 => 1, 2 => 1}
      worker = paused(fn -> send_once(ctx) end)

      update(ctx, &interrupt(&1, change))

      assert {:error, :reconcile_only} = send_once(ctx)

      update(ctx, fn state ->
        # 恢复原权限、披露或实际地址不恢复已中断的修订。
        state = put_in(state.proofs[1], %{revision: 2, continuity: 2, reasons: @eligible})
        put_in(state.routes[1], unquote(Macro.escape(restored_route)))
      end)

      assert {:error, :reconcile_only} = resume(worker)
      assert {:ok, :observed} = reconcile(ctx, {@identity, :not_found})
      assert attempt(ctx) == attempt
      assert calls(ctx) == []
    end
  end

  test "新键、代次、请求内容引用与缺失连续性证明都不能领取原包", ctx do
    assert {:ok, %{attempt: attempt}} = freeze(ctx)
    assert {:error, :reconcile_only} = send_once(ctx, identity: put_elem(@identity, 2, "new-key"))
    assert {:error, :reconcile_only} = send_once(ctx, identity: put_elem(@identity, 3, 2))
    assert {:error, :reconcile_only} = send_once(ctx, request_ref: "changed-body")
    assert {:error, :reconcile_only} = send_once(ctx, request_ref: nil)

    update(ctx, fn state -> put_in(state.proofs[1].continuity, nil) end)
    assert {:error, :reconcile_only} = send_once(ctx)
    assert attempt(ctx) == attempt
    assert calls(ctx) == []
  end

  test "查无记录无法开启接管，旧执行者跨窗口恢复也不能首次调用", ctx do
    assert {:ok, %{attempt: attempt}} = freeze(ctx)
    worker = paused(fn -> send_once(ctx) end)
    assert {:ok, :observed} = reconcile(ctx, {@identity, :not_found})
    assert {:error, :reconcile_only} = send_once(ctx, owner: "takeover")

    update(ctx, fn state -> %{state | now: 46} end)
    assert {:error, :reconcile_only} = resume(worker)
    assert attempt(ctx) == attempt
    assert calls(ctx) == []
  end

  test "受理后本地确认丢失，人工核对与旧执行者竞争不能产生第二次调用", ctx do
    assert {:ok, %{attempt: _}} = freeze(ctx)
    assert {:ok, :submitted} = send_once(ctx)
    assert %{state: :unknown, started: true} = attempt(ctx)

    worker = paused(fn -> send_once(ctx) end)
    operator = paused(fn -> reconcile(ctx, List.first(calls(ctx))) end)

    assert {:ok, :observed} = reconcile(ctx, {@identity, :not_found})

    assert {:error, :attempt_mismatch} =
             reconcile(ctx, {put_elem(@identity, 3, 2), {:accepted, "other-receipt"}})

    assert %{state: :unknown, started: true} = attempt(ctx)

    update(ctx, fn state -> %{state | now: 46} end)
    assert {:error, :reconcile_only} = send_once(ctx, owner: "operator")
    send(worker.pid, :resume)
    send(operator.pid, :resume)
    assert {:error, :reconcile_only} = Task.await(worker)
    assert {:ok, :observed} = Task.await(operator)
    assert {:ok, :observed} = reconcile(ctx, {@identity, :response_lost})

    assert %{state: :confirmed, outcome: :accepted, items: [1, 2]} = attempt(ctx)
    assert calls(ctx) == [{@identity, {:accepted, "receipt"}}]
  end

  defp update(ctx, change), do: Agent.update(ctx.store, change)

  defp attempt(ctx) do
    {:email, account, key, _generation} = @identity
    Agent.get(ctx.store, &Map.fetch!(&1.schedule.attempts, {account, key}))
  end

  defp calls(ctx), do: Agent.get(ctx.provider, & &1)

  defp interrupt(state, :unsubscribe), do: put_in(state.proofs[1].reasons, @invalid)

  # 撤权后权威读取暂不可用，旧证据不能作为默认值。
  defp interrupt(state, :revoke), do: %{state | proofs: Map.delete(state.proofs, 1)}
  defp interrupt(state, :change_disclosure), do: put_in(state.routes[1], {41, 1, :private})
  defp interrupt(state, :change_address), do: put_in(state.routes[1], {41, 2, :public})

  defp paused(action) do
    parent = self()

    task =
      Task.async(fn ->
        send(parent, {self(), :paused})

        receive do
          :resume -> action.()
        end
      end)

    pid = task.pid
    assert_receive {^pid, :paused}, 1_000
    task
  end

  defp resume(worker) do
    send(worker.pid, :resume)
    Task.await(worker)
  end

  defp freeze(ctx) do
    commit(ctx, fn state ->
      current = Map.take(state, [:channel_enabled, :now, :proofs])
      DeliverySchedule.freeze_checked(state.schedule, ctx.claim, @identity, @request, current)
    end)
  end

  defp send_once(ctx, overrides \\ []) do
    commit(ctx, fn state ->
      {identity, overrides} = Keyword.pop(overrides, :identity, @identity)
      continuity = Map.new(state.proofs, fn {id, proof} -> {id, proof.continuity} end)

      current = %{
        owner: "original",
        request_ref: @request,
        routes: state.routes,
        continuity: continuity,
        channel_enabled: state.channel_enabled,
        continuous_eligibility:
          Enum.all?(state.proofs, fn {_id, proof} -> proof.reasons == @eligible end),
        first_call_valid: state.now <= 45
      }

      # 夹具在同一串行边界模拟实际调用，领取凭据不会交回暂停的执行者。
      case DeliverySchedule.start(
             state.schedule,
             identity,
             Map.merge(current, Map.new(overrides))
           ) do
        {:ok, {schedule, attempt}} ->
          Agent.update(ctx.provider, &[{attempt.identity, {:accepted, "receipt"}} | &1])
          {:ok, {schedule, :submitted}}

        {:error, _} = error ->
          error
      end
    end)
  end

  defp reconcile(ctx, observation) do
    commit(ctx, fn state ->
      case DeliverySchedule.observe(state.schedule, observation) do
        {:ok, schedule} -> {:ok, {schedule, :observed}}
        {:error, _} = error -> error
      end
    end)
  end

  defp commit(ctx, transition) do
    Agent.get_and_update(ctx.store, fn state ->
      case transition.(state) do
        {:ok, {schedule, result}} -> {{:ok, result}, %{state | schedule: schedule}}
        {:error, _} = error -> {error, state}
      end
    end)
  end
end
