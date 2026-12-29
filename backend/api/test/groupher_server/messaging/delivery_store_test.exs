defmodule GroupherServer.Test.Messaging.DeliveryStoreTest do
  use ExUnit.Case, async: false

  import Ecto.Query
  import GroupherServer.Support.Factory

  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{Accounts, Messaging, Repo}
  alias Accounts.Model.User
  alias Messaging.DeliveryProvider, as: Provider
  alias Messaging.DeliveryStore, as: Store

  # 独立连接必须看见已提交的收件人。账号有物理删除保护，整套夹具复用一个只读身份。
  setup_all do
    user =
      run(fn ->
        login = "msg_delivery_store_fixture"

        case Repo.get_by(User, login: login) do
          nil ->
            {:ok, user} = db_insert(:user, %{login: login})
            user

          user ->
            user
        end
      end)

    %{recipient: user.id, route: {user.id, 1, :private}}
  end

  setup ctx do
    {:ok, ledger} = Agent.start_link(fn -> [] end)
    {:ok, notices} = Agent.start(fn -> [] end)
    account = "fixture_" <> Ecto.UUID.generate()

    on_exit(fn ->
      ids = Agent.get(notices, & &1)
      Agent.stop(notices)
      run(fn -> cleanup(ctx.recipient, ids, account) end)
    end)

    %{ledger: ledger, notices: notices, account: account}
  end

  defp cleanup(recipient, ids, account) do
    facts =
      from(n in "notice_facts",
        prefix: "messaging",
        where: n.recipient_id == ^recipient and n.id in ^ids
      )

    deliveries =
      from(d in "notice_deliveries",
        prefix: "messaging",
        where: d.notice_id in subquery(from(n in facts, select: n.id))
      )

    attempts = from(a in "email_attempts", prefix: "messaging", where: a.account == ^account)

    assert {:ok, :clean} =
             Repo.transaction(fn ->
               delivery_ids = Repo.all(from(d in deliveries, select: d.id))

               for table <- ~w(email_attempt_items email_deliveries) do
                 query =
                   from(d in table, prefix: "messaging", where: d.delivery_id in ^delivery_ids)

                 Repo.delete_all(query)
                 refute Repo.exists?(query)
               end

               Repo.delete_all(deliveries)
               Repo.delete_all(facts)

               receipts =
                 from(r in "email_receipts",
                   prefix: "messaging",
                   where: r.attempt_id in subquery(from(a in attempts, select: a.id))
                 )

               Repo.delete_all(receipts)
               refute Repo.exists?(receipts)
               Repo.delete_all(attempts)
               :clean
             end)

    refute Repo.exists?(deliveries)
    refute Repo.exists?(facts)
    refute Repo.exists?(attempts)
  end

  @tag :tmp_dir
  test "独立文件账本重启后恢复受理和未知，拒绝缺失文件", ctx do
    path = Path.join(ctx.tmp_dir, "provider.dets")
    on_exit(fn -> File.rm(path) end)
    assert {:error, _} = Provider.start_link(:restore, path)
    {:ok, provider} = Provider.start_link(:new, path)
    accepted = package(ctx, 1)
    unknown = package(ctx, 1)

    for {attempt, response} <- [{accepted, :disconnect}, {unknown, :unknown}] do
      assert {:ok, :response_lost} =
               run(fn ->
                 Provider.submit(
                   provider,
                   attempt.identity,
                   fn -> evidence(ctx, attempt) end,
                   response
                 )
               end)
    end

    assert {:ok, :isolated} = Provider.isolate(provider, [])
    assert {:ok, :closed} = Provider.close(provider)
    {:ok, restored} = Provider.start_link(:restore, path)

    assert {:ok, %{state: :confirmed}} =
             run(fn -> Provider.reconcile(restored, accepted.identity) end)

    assert {:ok, %{state: :unknown}} =
             run(fn -> Provider.reconcile(restored, unknown.identity) end)

    assert {:error, :reconcile_only} =
             run(fn ->
               Provider.submit(
                 restored,
                 unknown.identity,
                 fn -> evidence(ctx, unknown) end,
                 :accept
               )
             end)

    fresh = package(ctx, 1)
    {:email, account, key, _} = fresh.identity
    assert {:ok, %{keys: [business_key]}} = run(fn -> Store.proof(fresh.identity) end)
    ledger = Agent.get(restored, & &1)
    refute MapSet.member?(ledger.request_keys, {account, key})
    refute Map.has_key?(ledger.items, business_key)

    assert {:error, :reconcile_only} =
             run(fn ->
               Provider.submit(restored, fresh.identity, fn -> evidence(ctx, fresh) end, :accept)
             end)

    assert {:ok, %{state: :unknown, started: false}} = run(fn -> Store.proof(fresh.identity) end)
    assert %{calls: 2, accepted: 1} = Agent.get(restored, & &1)
    assert {:ok, :closed} = Provider.close(restored)
  end

  @tag :tmp_dir
  test "同一文件只允许一个账本，双连接重放只受理一次，关闭后可重开", ctx do
    path = Path.join(ctx.tmp_dir, "single-writer.dets")
    on_exit(fn -> File.rm(path) end)
    {:ok, provider} = Provider.start_link(:new, path)
    assert {:error, :ledger_busy} = Provider.start_link(:restore, path)
    assert {:error, :ledger_busy} = Provider.start_link(:new, path)
    attempt = package(ctx, 1)

    [{:accepted, _}] =
      race(fn ->
        Provider.submit(provider, attempt.identity, fn -> evidence(ctx, attempt) end, :accept)
      end)

    assert {:ok, :closed} = Provider.close(provider)
    {:ok, restored} = Provider.start_link(:restore, path)

    assert {:error, :reconcile_only} =
             run(fn ->
               Provider.submit(
                 restored,
                 attempt.identity,
                 fn -> evidence(ctx, attempt) end,
                 :accept
               )
             end)

    assert {:ok, %{state: :confirmed}} =
             run(fn -> Provider.reconcile(restored, attempt.identity) end)

    assert %{calls: 1, accepted: 1} = Agent.get(restored, & &1)
    assert {:ok, :closed} = Provider.close(restored)
  end

  @tag :tmp_dir
  test "损坏或缺证账本不能重开，异常退出保留占用标记", ctx do
    path = Path.join(ctx.tmp_dir, "damaged.dets")

    on_exit(fn ->
      File.rm(path)
      File.rmdir(path <> ".lock")
    end)

    File.write!(path, "invalid")
    assert {:error, :ledger_unavailable} = Provider.start_link(:restore, path)
    assert {:error, :ledger_unavailable} = Provider.start_link(:new, path)
    File.rm!(path)
    {:ok, writer} = Provider.start_link(:new, path)
    assert {:ok, :closed} = Provider.close(writer)
    {:ok, table} = :dets.open_file(:fixture_damaged, file: String.to_charlist(path))
    [{:ledger, snapshot, digest}] = :dets.lookup(table, :ledger)
    :ok = :dets.insert(table, {:ledger, %{snapshot | accepted: 1}, digest})
    :ok = :dets.close(table)
    assert {:error, :ledger_unavailable} = Provider.start_link(:restore, path)
    File.rm!(path)
    {:ok, owner} = Provider.start_link(:new, path)
    Agent.stop(owner)
    assert {:error, :ledger_busy} = Provider.start_link(:restore, path)
  end

  @tag :tmp_dir
  test "持久写故障后，即使磁盘句柄恢复，在途调用仍拒绝登记", ctx do
    path = Path.join(ctx.tmp_dir, "write-fault.dets")
    table = {Provider, path}
    assert {:ok, writer} = Provider.start_link(:new, path)
    attempt = package(ctx, 1)

    read = fn ->
      unless Process.get(:delivery_write_fault) do
        Process.put(:delivery_write_fault, true)
        assert :ok = Agent.get(writer, fn _ -> :dets.close(table) end)
        assert {:error, :ledger_unavailable} = Provider.isolate(writer, [])

        assert {:ok, ^table} =
                 Agent.get(writer, fn _ ->
                   :dets.open_file(table, file: String.to_charlist(path), repair: false)
                 end)
      end

      evidence(ctx, attempt)
    end

    assert {:error, :ledger_unavailable} =
             run(fn -> Provider.submit(writer, attempt.identity, read, :accept) end)

    assert %{calls: 0, accepted: 0, failed: true} = Agent.get(writer, & &1)

    assert {:ok, %{state: :unknown, started: true}} =
             run(fn -> Store.proof(attempt.identity) end)

    assert {:error, :ledger_unavailable} = Provider.close(writer)
    assert {:error, :ledger_busy} = Provider.start_link(:restore, path)
  end

  @tag :tmp_dir
  test "账本句柄丢失后直接关闭返回错误，停止 Agent 并保留锁", ctx do
    path = Path.join(ctx.tmp_dir, "close-fault.dets")
    assert {:ok, writer} = Provider.start_link(:new, path)
    assert :ok = Agent.get(writer, fn _ -> :dets.close({Provider, path}) end)

    assert {:error, :ledger_unavailable} = Provider.close(writer)
    refute Process.alive?(writer)
    assert File.dir?(path <> ".lock")
    assert {:error, :ledger_busy} = Provider.start_link(:restore, path)
  end

  @tag :tmp_dir
  test "关闭等待已进入的调用，拒绝新操作，重开仍保留原受理", ctx do
    path = Path.join(ctx.tmp_dir, "drain.dets")
    on_exit(fn -> File.rm(path) end)
    {:ok, ledger} = Provider.start_link(:new, path)
    attempt = package(ctx, 1)
    parent = self()

    current = fn ->
      send(parent, :inflight)

      receive do
        :resume -> evidence(ctx, attempt)
      after
        5_000 -> flunk("fixture barrier expired")
      end
    end

    submitting =
      Task.async(fn ->
        run(fn -> Provider.submit(ledger, attempt.identity, current, :accept) end)
      end)

    assert_receive :inflight, 5_000
    closing = Task.async(fn -> Provider.close(ledger) end)

    try do
      wait_closing(ledger, System.monotonic_time(:millisecond) + 2_000)
      assert {:error, :ledger_closed} = Provider.isolate(ledger, [])

      assert {:error, :ledger_closed} =
               Provider.submit(ledger, attempt.identity, current, :accept)

      assert {:error, :ledger_busy} = Provider.start_link(:restore, path)
    after
      send(submitting.pid, :resume)
    end

    assert_receive :inflight, 5_000
    send(submitting.pid, :resume)
    assert {:ok, {:accepted, _}} = Task.await(submitting)
    assert {:ok, :closed} = Task.await(closing)
    {:ok, restored} = Provider.start_link(:restore, path)

    assert {:ok, %{state: :confirmed}} =
             run(fn -> Provider.reconcile(restored, attempt.identity) end)

    assert %{calls: 1, accepted: 1} = Agent.get(restored, & &1)
    assert {:ok, :closed} = Provider.close(restored)
  end

  @tag :tmp_dir
  test "两个不同文件在同一 BEAM 独立打开和关闭", ctx do
    paths = for name <- ["alpha", "beta"], do: Path.join(ctx.tmp_dir, name <> ".dets")
    on_exit(fn -> Enum.each(paths, &File.rm/1) end)
    [left, right] = paths
    {:ok, first} = Provider.start_link(:new, left)
    {:ok, second} = Provider.start_link(:new, right)
    assert {:ok, :isolated} = Provider.isolate(first, [])
    assert {:ok, :closed} = Provider.close(first)
    assert %{recovery: nil} = Agent.get(second, & &1)
    {:ok, restored} = Provider.start_link(:restore, left)
    assert %{recovery: %MapSet{}} = Agent.get(restored, & &1)
    assert {:ok, :closed} = Provider.close(restored)
    assert {:ok, :closed} = Provider.close(second)
  end

  test "独立账本保留受理，确认丢失后跨 25 小时只允许对账", ctx do
    {:ok, provider} = Provider.start_link()
    attempt = package(ctx, 50)
    [first | _] = attempt.items

    task =
      Task.async(fn ->
        run(fn ->
          Provider.submit(
            provider,
            attempt.identity,
            fn -> evidence(ctx, attempt) end,
            :disconnect
          )
        end)
      end)

    assert {:ok, :response_lost} = Task.await(task)

    assert {:ok, %{state: :unknown, started: true}} =
             run(fn -> Store.observe({attempt.identity, :not_found}) end)

    assert {1, nil} =
             run(fn ->
               notice = fact_id(first)

               Repo.update_all(
                 from(n in "notice_facts", prefix: "messaging", where: n.id == ^notice),
                 set: [withdrawn_at: DateTime.utc_now(:second), revision: 2]
               )
             end)

    later = %{evidence(ctx, attempt) | first_call_valid: false}

    assert {:error, :reconcile_only} =
             run(fn ->
               Provider.submit(provider, attempt.identity, fn -> later end, :accept)
             end)

    assert {:ok, []} = run(fn -> Store.scan_due(ctx.recipient, 10 + 25 * 3600, 100) end)

    assert {:ok, %{state: :confirmed, items: items}} =
             run(fn -> Provider.reconcile(provider, attempt.identity) end)

    assert items == attempt.items
    assert %{calls: 1, accepted: 1} = Agent.get(provider, & &1)
  end

  test "回调先到，重复、错账户、迟到失败和退信不重开受理", ctx do
    {:ok, provider} = Provider.start_link()
    attempt = package(ctx, 2)
    identity = attempt.identity

    assert {:ok, response} =
             run(fn ->
               Provider.submit(provider, identity, fn -> evidence(ctx, attempt) end, :accept)
             end)

    assert {:ok, event} = Provider.issue(provider, identity, "event-1", :accepted)
    assert {:ok, ^event} = Provider.issue(provider, identity, "event-1", :accepted)
    assert {:error, :event_mismatch} = Provider.issue(provider, identity, "event-1", :failed)

    assert {:error, :event_mismatch} =
             run(fn -> Provider.callback(provider, %{event | source: make_ref()}) end)

    {channel, _, key, generation} = identity
    forged = %{event | identity: {channel, "other", key, generation}}
    assert {:error, :event_mismatch} = run(fn -> Provider.callback(provider, forged) end)
    assert {:ok, %{state: :confirmed}} = run(fn -> Provider.callback(provider, event) end)
    assert {:ok, %{state: :confirmed}} = run(fn -> Provider.callback(provider, event) end)
    assert {:ok, failed} = Provider.issue(provider, identity, "event-2", :failed)
    assert {:ok, %{state: :confirmed}} = run(fn -> Provider.callback(provider, failed) end)
    assert {:ok, bounced} = Provider.issue(provider, identity, "event-3", :bounced)
    assert {:ok, %{state: :confirmed}} = run(fn -> Provider.callback(provider, bounced) end)

    assert {:ok, %{state: :confirmed}} =
             run(fn -> Provider.response(provider, identity, response) end)

    assert {:error, :response_mismatch} =
             run(fn -> Provider.response(provider, identity, :response_lost) end)

    assert %{calls: 1, accepted: 1, requests: %{^identity => %{bounced: true}}} =
             Agent.get(provider, & &1)
  end

  test "永久未知拒绝新调用，独立新项目仍可确认", ctx do
    {:ok, provider} = Provider.start_link()
    attempt = package(ctx, 2)

    assert {:ok, :response_lost} =
             run(fn ->
               Provider.submit(
                 provider,
                 attempt.identity,
                 fn -> evidence(ctx, attempt) end,
                 :unknown
               )
             end)

    assert {:ok, %{state: :unknown}} =
             run(fn -> Provider.reconcile(provider, attempt.identity) end)

    assert {:error, :event_mismatch} =
             Provider.issue(provider, attempt.identity, "event-1", :accepted)

    assert {:error, :reconcile_only} =
             run(fn ->
               Provider.submit(
                 provider,
                 attempt.identity,
                 fn -> evidence(ctx, attempt) end,
                 :accept
               )
             end)

    other = package(ctx, 1)

    assert {:ok, {:accepted, _}} =
             run(fn ->
               Provider.submit(provider, other.identity, fn -> evidence(ctx, other) end, :accept)
             end)

    assert {:ok, %{state: :confirmed}} =
             run(fn -> Provider.reconcile(provider, other.identity) end)

    assert {:ok, %{state: :unknown}} =
             run(fn -> Provider.reconcile(provider, attempt.identity) end)

    assert %{calls: 2, accepted: 1} = Agent.get(provider, & &1)
  end

  test "隔离回档丢失本地尝试后按业务身份阻止换键及拆包", ctx do
    {:ok, provider} = Provider.start_link()
    occurrences = [Ecto.UUID.generate(), Ecto.UUID.generate()]
    notices = Enum.map(occurrences, &fact(ctx, &1))
    original = package_for(ctx, notices)

    assert {:ok, :response_lost} =
             run(fn ->
               Provider.submit(
                 provider,
                 original.identity,
                 fn -> evidence(ctx, original) end,
                 :disconnect
               )
             end)

    assert {:ok, event} = Provider.issue(provider, original.identity, "early-event", :accepted)
    assert {:ok, %{keys: keys}} = run(fn -> Store.proof(original.identity) end)
    assert {:ok, :isolated} = Provider.isolate(provider, keys)
    # 仅恢复本例创建的投递记录，账本和原发生身份保留在回档域外。
    run(fn -> cleanup(ctx.recipient, notices, ctx.account) end)
    assert {:error, :attempt_mismatch} = run(fn -> Provider.callback(provider, event) end)
    restored = Enum.map(occurrences, &fact(ctx, &1))
    assert restored != notices
    candidate = package_for(ctx, restored)
    assert candidate.items != original.items
    assert candidate.identity != original.identity

    assert {:ok, %{original: identity, result: {:accepted, _}}} =
             run(fn -> Provider.recovery(provider, candidate.identity) end)

    assert identity == original.identity

    assert {:error, :reconcile_only} =
             run(fn ->
               Provider.submit(
                 provider,
                 candidate.identity,
                 fn -> evidence(ctx, candidate) end,
                 :accept
               )
             end)

    assert {:ok, %{state: :unknown, started: false}} =
             run(fn -> Store.proof(candidate.identity) end)

    run(fn -> cleanup(ctx.recipient, restored, ctx.account) end)
    split = package_for(ctx, [fact(ctx, hd(occurrences))])
    assert {:error, :reconcile_only} = run(fn -> Provider.recovery(provider, split.identity) end)

    assert {:error, :reconcile_only} =
             run(fn ->
               Provider.submit(provider, split.identity, fn -> evidence(ctx, split) end, :accept)
             end)

    assert %{calls: 1, accepted: 1} = Agent.get(provider, & &1)
  end

  test "回档后相同账户和请求键不能换代发给独立业务身份", ctx do
    {:ok, provider} = Provider.start_link()
    original_notice = fact(ctx)
    original = package_for(ctx, [original_notice])

    assert {:ok, {:accepted, _}} =
             run(fn ->
               Provider.submit(
                 provider,
                 original.identity,
                 fn -> evidence(ctx, original) end,
                 :accept
               )
             end)

    {:email, account, key, generation} = original.identity
    run(fn -> cleanup(ctx.recipient, [original_notice], ctx.account) end)
    replacement = {:email, account, key, generation + 1}
    candidate = package_for(Map.put(ctx, :identity, replacement), [fact(ctx)])
    assert candidate.identity == replacement
    assert {:ok, %{keys: keys}} = run(fn -> Store.proof(replacement) end)
    assert {:ok, :isolated} = Provider.isolate(provider, keys)
    assert {:error, :missing_evidence} = run(fn -> Provider.recovery(provider, replacement) end)

    assert {:error, :reconcile_only} =
             run(fn ->
               Provider.submit(provider, replacement, fn -> evidence(ctx, candidate) end, :accept)
             end)

    assert {:ok, %{state: :unknown, started: false}} = run(fn -> Store.proof(replacement) end)
    assert %{calls: 1, accepted: 1} = Agent.get(provider, & &1)
  end

  test "回档恢复永久未知与已撤权事实，缺证范围保持隔离", ctx do
    {:ok, provider} = Provider.start_link()
    occurrence = Ecto.UUID.generate()
    notice = fact(ctx, occurrence)
    attempt = package_for(ctx, [notice])

    assert {:ok, :response_lost} =
             run(fn ->
               Provider.submit(
                 provider,
                 attempt.identity,
                 fn -> evidence(ctx, attempt) end,
                 :unknown
               )
             end)

    healthy_ref = Ecto.UUID.generate()
    healthy_keys = [{ctx.recipient, "shared", 0, "publication", healthy_ref, :email, "shared"}]
    assert {:ok, %{keys: keys}} = run(fn -> Store.proof(attempt.identity) end)
    assert {:ok, :isolated} = Provider.isolate(provider, healthy_keys ++ keys)
    run(fn -> cleanup(ctx.recipient, [notice], ctx.account) end)
    restored = fact(ctx, occurrence)
    candidate = package_for(ctx, [restored])

    assert {:ok, %{original: identity, result: :not_found}} =
             run(fn -> Provider.recovery(provider, candidate.identity) end)

    assert identity == attempt.identity

    assert {:error, :reconcile_only} =
             run(fn ->
               Provider.submit(
                 provider,
                 candidate.identity,
                 fn -> evidence(ctx, candidate) end,
                 :accept
               )
             end)

    assert {1, nil} =
             run(fn ->
               Repo.update_all(
                 from(n in "notice_facts", prefix: "messaging", where: n.id == ^restored),
                 set: [withdrawn_at: DateTime.utc_now(:second), revision: 2]
               )
             end)

    assert {:error, :reconcile_only} = run(fn -> invoke(ctx, candidate) end)
    assert [] == Agent.get(ctx.ledger, & &1)
    other = package(ctx, 1)

    assert {:error, :missing_evidence} =
             run(fn -> Provider.recovery(provider, other.identity) end)

    assert {:error, :reconcile_only} =
             run(fn ->
               Provider.submit(provider, other.identity, fn -> evidence(ctx, other) end, :accept)
             end)

    healthy = package_for(ctx, [fact(ctx, healthy_ref)])

    assert {:ok, {:accepted, _}} =
             run(fn ->
               Provider.submit(
                 provider,
                 healthy.identity,
                 fn -> evidence(ctx, healthy) end,
                 :accept
               )
             end)

    assert {:ok, %{state: :confirmed}} =
             run(fn -> Provider.reconcile(provider, healthy.identity) end)

    assert %{calls: 2, accepted: 1} = Agent.get(provider, & &1)
  end

  test "并发分配、重排、领取和冻结只保留一个身份", ctx do
    notice = fact(ctx)
    [id] = race(fn -> Store.plan(notice, "shared", 1, ctx.route, %{weekly: 10}) end)
    assert {:ok, old} = run(fn -> Store.claim([id], "old", 10, true) end)

    assert {:ok, ^id} =
             run(fn -> Store.plan(notice, "shared", 2, ctx.route, %{immediate: 10}) end)

    assert {:error, :stale_claim} = run(fn -> freeze(ctx, old) end)
    [claim] = race(fn -> Store.claim([id], "worker", 10, true) end)
    [%{attempt: attempt}] = race(fn -> freeze(ctx, claim) end)
    assert attempt.items == [id]
    assert [{"unknown", 2, due_at}] = delivery_state([id])
    assert DateTime.to_unix(due_at) == 10

    assert {:error, :frozen} =
             run(fn -> Store.plan(notice, "shared", 3, ctx.route, %{daily: 20}) end)

    assert {:ok, %{state: :unknown}} =
             run(fn -> Store.observe({attempt.identity, :not_found}) end)

    assert {:ok, %{state: :released}} =
             run(fn ->
               Store.observe({attempt.identity, {:never_accepted, :key_permanently_closed}})
             end)

    assert [{"cancelled", 2, _}] = delivery_state([id])
    assert {:ok, ^id} = run(fn -> Store.plan(notice, "shared", 3, ctx.route, %{daily: 20}) end)

    assert {:error, :stale_plan} =
             run(fn -> Store.plan(notice, "shared", 3, ctx.route, %{daily: 30}) end)

    assert {:ok, %{state: :released}} =
             run(fn -> Store.observe({attempt.identity, {:accepted, "late"}}) end)
  end

  test "受理后丢失确认，独立连接只调用一次，原键对账结清整包", ctx do
    attempt = package(ctx, 2)
    [true] = race(fn -> invoke(ctx, attempt) end)
    assert [message] = Agent.get(ctx.ledger, & &1)
    assert message == attempt.message

    assert {:ok, %{state: :unknown, started: true}} =
             run(fn -> Store.observe({attempt.identity, :not_found}) end)

    assert {:error, :reconcile_only} = run(fn -> invoke(ctx, attempt) end)

    assert {:ok, %{state: :confirmed}} =
             run(fn -> Store.observe({attempt.identity, {:accepted, "receipt"}}) end)

    assert {:ok, %{state: :confirmed}} =
             run(fn -> Store.observe({attempt.identity, :response_lost}) end)

    assert {:error, :frozen} =
             run(fn ->
               Store.plan(fact_id(hd(attempt.items)), "shared", 2, ctx.route, %{daily: 20})
             end)

    assert [{"accepted", 2}] =
             run(fn ->
               Repo.all(
                 from(d in "notice_deliveries",
                   prefix: "messaging",
                   where: d.id in ^attempt.items and not is_nil(d.accepted_at),
                   group_by: d.state,
                   select: {d.state, count()}
                 )
               )
             end)
  end

  test "领取提交后资格中断，整包零调用且无法接管", ctx do
    attempt = package(ctx, 50)
    {:ok, checks} = Agent.start_link(fn -> 0 end)

    current = fn ->
      count = Agent.get_and_update(checks, &{&1, &1 + 1})
      proof = evidence(ctx, attempt)

      if count == 0 do
        proof
      else
        %{proof | continuity: Map.put(proof.continuity, hd(attempt.items), 2)}
      end
    end

    assert {:error, :reconcile_only} =
             run(fn ->
               Store.invoke(attempt.identity, current, fn _ -> flunk("unexpected") end)
             end)

    assert {:error, :reconcile_only} = run(fn -> invoke(ctx, attempt) end)
    assert [] == Agent.get(ctx.ledger, & &1)

    assert {:ok, %{started: true, state: :unknown}} =
             run(fn -> Store.observe({attempt.identity, :not_found}) end)
  end

  test "原请求变化、领取后退出、查无记录和迟到封键", ctx do
    attempt = package(ctx, 1)
    changed = %{evidence(ctx, attempt) | message: %{attempt.message | body: "changed"}}

    assert {:error, :reconcile_only} =
             run(fn ->
               Store.invoke(attempt.identity, fn -> changed end, fn _ -> flunk("unexpected") end)
             end)

    assert catch_exit(
             run(fn ->
               Store.invoke(attempt.identity, fn -> evidence(ctx, attempt) end, fn _ ->
                 exit(:lost)
               end)
             end)
           ) == :lost

    assert {:error, :reconcile_only} = run(fn -> invoke(ctx, attempt) end)

    assert {:ok, %{state: :unknown, started: true}} =
             run(fn -> Store.observe({attempt.identity, :not_found}) end)

    assert {:ok, %{state: :released}} =
             run(fn ->
               Store.observe({attempt.identity, {:never_accepted, :key_permanently_closed}})
             end)
  end

  test "未知整包不影响独立项目，错误代次拒绝对账", ctx do
    attempt = package(ctx, 2)
    other = package(ctx, 1)
    assert {:ok, true} = run(fn -> invoke(ctx, other) end)

    assert {:ok, %{state: :confirmed}} =
             run(fn -> Store.observe({other.identity, {:accepted, "ok"}}) end)

    assert {:ok, %{state: :unknown}} =
             run(fn -> Store.observe({attempt.identity, :not_found}) end)

    assert {:error, :attempt_mismatch} =
             run(fn ->
               {channel, account, key, _} = attempt.identity
               Store.observe({{channel, account, key, 2}, {:accepted, "ok"}})
             end)

    assert {:ok, %{state: :unknown, outcome: {:rate_limited, 60}}} =
             run(fn -> Store.observe({attempt.identity, {:rate_limited, 60}}) end)

    assert {:error, :reconcile_only} = run(fn -> invoke(ctx, attempt) end)
  end

  test "同窗失效和未决独立分流，冲突请求不占用原项目", ctx do
    original = package(ctx, 1)

    ids =
      for _ <- 1..3 do
        notice = fact(ctx)
        {:ok, id} = run(fn -> Store.plan(notice, "shared", 1, ctx.route, %{daily: 10}) end)
        id
      end

    [valid, invalid, waiting] = ids
    {:ok, claim} = run(fn -> Store.claim(ids, "worker", 10, true) end)
    proof = fn reasons -> %{revision: 1, continuity: 1, reasons: reasons} end

    current = fn ->
      %{
        channel_enabled: true,
        now: 10,
        routes: Map.new(ids, &{&1, ctx.route}),
        proofs: %{
          valid => proof.(%{mention: :eligible}),
          invalid => proof.(%{mention: :invalid, interaction: :invalid, subscription: :invalid}),
          waiting => proof.(%{})
        }
      }
    end

    assert {:error, :stale_claim} =
             run(fn -> Store.freeze(claim, original.identity, "request", current) end)

    identity = {:email, ctx.account, String.replace(Ecto.UUID.generate(), "-", ""), 1}

    assert {:ok, %{attempt: %{items: [^valid]}, outcomes: outcomes}} =
             run(fn -> Store.freeze(claim, identity, "request", current) end)

    assert outcomes[invalid] == {:error, :invalid}
    assert outcomes[waiting] == {:error, :deferred}
    assert {:error, :not_claimable} = run(fn -> Store.claim([waiting], "worker", 10, true) end)

    assert {:ok, [%{id: ^waiting, notice_id: notice, scope: scope, revision: 1}]} =
             run(fn -> Store.scan_deferred(ctx.recipient, 0, 1) end)

    assert {:ok, []} = run(fn -> Store.scan_deferred(ctx.recipient, waiting, 1) end)
    assert {:ok, ^waiting} = run(fn -> Store.plan(notice, scope, 2, ctx.route, %{daily: 20}) end)
    assert {:ok, []} = run(fn -> Store.scan_deferred(ctx.recipient, 0, 100) end)
    assert {:ok, [^waiting]} = run(fn -> Store.scan_due(ctx.recipient, 20, 100) end)
  end

  test "领取进程退出后补扫，原执行者同名接管仍拒绝旧凭据", ctx do
    notice = fact(ctx)
    {:ok, id} = run(fn -> Store.plan(notice, "shared", 1, ctx.route, %{weekly: 10}) end)
    assert {:ok, []} = run(fn -> Store.scan_due(ctx.recipient, 9, 1) end)
    assert {:ok, [^id]} = run(fn -> Store.scan_due(ctx.recipient, 10, 1) end)
    task = Task.async(fn -> run(fn -> Store.claim([id], "worker", 10, true) end) end)
    assert {:ok, old} = Task.await(task)
    assert {:ok, []} = run(fn -> Store.scan_due(ctx.recipient, 39, 1) end)
    assert {:error, :not_claimable} = run(fn -> Store.claim([id], "worker", 39, true) end)
    assert {:ok, [^id]} = run(fn -> Store.scan_due(ctx.recipient, 40, 1) end)
    assert {:error, :stale_claim} = run(fn -> freeze(ctx, old, 40) end)
    [next] = race(fn -> Store.claim([id], "worker", 40, true) end)
    assert {:error, :stale_claim} = run(fn -> freeze(ctx, old, 10) end)
    assert {:ok, %{attempt: attempt}} = run(fn -> freeze(ctx, next, 40) end)
    assert {:ok, []} = run(fn -> Store.scan_due(ctx.recipient, 100, 1) end)
    assert {:error, :not_claimable} = run(fn -> Store.claim([id], "worker", 100, true) end)

    assert {:ok, %{state: :unknown, started: false}} =
             run(fn -> Store.observe({attempt.identity, :not_found}) end)
  end

  test "补扫按到期点和 ID 限量，不跨收件人或提前领取", ctx do
    ids =
      for due <- [30, 10, 10] do
        notice = fact(ctx)
        {:ok, id} = run(fn -> Store.plan(notice, "shared", 1, ctx.route, %{daily: due}) end)
        id
      end

    [future, first, second] = ids
    assert {:ok, [^first]} = run(fn -> Store.scan_due(ctx.recipient, 10, 1) end)
    assert {:ok, [^first, ^second]} = run(fn -> Store.scan_due(ctx.recipient, 10, 100) end)

    assert {:ok, [^first, ^second, ^future]} =
             run(fn -> Store.scan_due(ctx.recipient, 30, 100) end)

    assert {:ok, []} = run(fn -> Store.scan_due(ctx.recipient + 1, 30, 100) end)
    assert {:error, :invalid_scan} = run(fn -> Store.scan_due(ctx.recipient, 30, 101) end)
    assert {:error, :not_claimable} = run(fn -> Store.claim([first], "worker", 10, false) end)
  end

  test "冻结前地址变化拒绝旧领取，原项目重排后保留新地址版本", ctx do
    notice = fact(ctx)
    {:ok, id} = run(fn -> Store.plan(notice, "shared", 1, ctx.route, %{daily: 10}) end)
    {:ok, claim} = run(fn -> Store.claim([id], "worker", 10, true) end)
    changed = %{ctx | route: {ctx.recipient, 2, :private}}
    assert {:error, :stale_claim} = run(fn -> freeze(changed, claim) end)

    assert {:ok, ^id} =
             run(fn -> Store.plan(notice, "shared", 2, changed.route, %{daily: 10}) end)

    assert {:error, :stale_claim} = run(fn -> freeze(ctx, claim) end)
    {:ok, new_claim} = run(fn -> Store.claim([id], "worker", 10, true) end)
    assert {:ok, %{attempt: attempt}} = run(fn -> freeze(changed, new_claim) end)
    assert {:error, :reconcile_only} = run(fn -> invoke(ctx, attempt) end)
    assert {:ok, true} = run(fn -> invoke(changed, attempt) end)
    assert [message] = Agent.get(ctx.ledger, & &1)
    assert message == attempt.message
  end

  test "冻结后地址或披露改变，整包只对账，原请求不能转发", ctx do
    attempt = package(ctx, 2)
    [first, second] = attempt.items

    for route <- [{ctx.recipient, 2, :private}, {ctx.recipient, 1, :public}] do
      proof = evidence(ctx, attempt)
      changed = %{proof | routes: Map.put(proof.routes, first, route)}

      assert {:error, :reconcile_only} =
               run(fn ->
                 Store.invoke(attempt.identity, fn -> changed end, fn _ -> flunk("unexpected") end)
               end)
    end

    assert {:error, :frozen} =
             run(fn ->
               Store.plan(fact_id(second), "shared", 2, ctx.route, %{weekly: 20})
             end)

    assert {:ok, %{state: :unknown, started: false, items: [^first, ^second]}} =
             run(fn -> Store.observe({attempt.identity, :not_found}) end)

    assert [] == Agent.get(ctx.ledger, & &1)
  end

  test "冻结后事实撤销，当前证据滞后也不能发，原键仍可确认", ctx do
    attempt = package(ctx, 2)
    [first | _] = attempt.items

    assert {1, nil} =
             run(fn ->
               notice = fact_id(first)

               Repo.update_all(
                 from(n in "notice_facts", prefix: "messaging", where: n.id == ^notice),
                 set: [withdrawn_at: DateTime.utc_now(:second), revision: 2]
               )
             end)

    assert {:error, :reconcile_only} = run(fn -> invoke(ctx, attempt) end)

    assert {:ok, %{state: :unknown, started: false}} =
             run(fn -> Store.observe({attempt.identity, :not_found}) end)

    assert {:ok, %{state: :confirmed}} =
             run(fn -> Store.observe({attempt.identity, {:accepted, "receipt"}}) end)

    assert [] == Agent.get(ctx.ledger, & &1)
  end

  test "冻结后全局关闭只限制当前调用，重开仍须匹配连续授权", ctx do
    attempt = package(ctx, 2)
    proof = evidence(ctx, attempt)

    for changed <- [
          %{proof | channel_enabled: false},
          %{proof | continuous_eligibility: false},
          %{proof | first_call_valid: false}
        ] do
      assert {:error, :reconcile_only} =
               run(fn ->
                 Store.invoke(attempt.identity, fn -> changed end, fn _ -> flunk("unexpected") end)
               end)
    end

    assert [] == Agent.get(ctx.ledger, & &1)
    assert {:ok, true} = run(fn -> invoke(ctx, attempt) end)
    assert [message] = Agent.get(ctx.ledger, & &1)
    assert message == attempt.message
  end

  test "同一事实的多个范围只锁一次，反序双连接都能冻结并独立对账", ctx do
    a = fact(ctx)
    b = fact(ctx)

    [a1, b1, b2, a2] =
      for {notice, scope} <- [{a, "one"}, {b, "one"}, {b, "two"}, {a, "two"}] do
        {:ok, id} = run(fn -> Store.plan(notice, scope, 1, ctx.route, %{daily: 10}) end)
        id
      end

    assert a1 < b1 and b1 < b2 and b2 < a2
    {:ok, first} = run(fn -> Store.claim([a1, b1], "worker", 10, true) end)
    {:ok, second} = run(fn -> Store.claim([b2, a2], "worker", 10, true) end)
    parent = self()

    locked = fn ->
      send(parent, {:locked, backend_pid()})

      receive do
        :resume -> :released
      after
        5_000 -> flunk("fixture barrier expired")
      end
    end

    holder = Task.async(fn -> run(fn -> freeze(ctx, first, 10, locked) end) end)
    assert_receive {:locked, holding}, 5_000

    waiter =
      Task.async(fn ->
        run(fn ->
          send(parent, {:waiting, backend_pid()})
          freeze(ctx, second)
        end)
      end)

    assert_receive {:waiting, waiting}, 5_000
    assert waiting != holding

    try do
      run(fn -> await_blocked(waiting, holding, System.monotonic_time(:millisecond) + 2_000) end)
    after
      send(holder.pid, :resume)
    end

    [{:ok, %{attempt: left}}, {:ok, %{attempt: right}}] =
      Task.await_many([holder, waiter], 10_000)

    assert left.items == [a1, b1]
    assert right.items == [b2, a2]

    assert {:ok, %{state: :confirmed}} =
             run(fn -> Store.observe({left.identity, {:accepted, "ok"}}) end)

    assert {:ok, %{state: :unknown}} = run(fn -> Store.observe({right.identity, :not_found}) end)
    assert [{"unknown", 1, _}, {"unknown", 1, _}] = delivery_state(right.items)
  end

  test "一条事实对应两个范围时，按事实与投递分别加锁", ctx do
    notice = fact(ctx)

    ids =
      for scope <- ["one", "two"] do
        {:ok, id} = run(fn -> Store.plan(notice, scope, 1, ctx.route, %{daily: 10}) end)
        id
      end

    {:ok, claim} = run(fn -> Store.claim(ids, "worker", 10, true) end)
    {:ok, %{attempt: attempt}} = run(fn -> freeze(ctx, claim) end)
    assert attempt.items == ids

    assert {:ok, %{state: :confirmed, items: ^ids}} =
             run(fn -> Store.observe({attempt.identity, {:accepted, "ok"}}) end)
  end

  test "持久化字段未知时拒绝领取和对账，保留原冻结归属", ctx do
    attempt = package(ctx, 1)
    [id] = attempt.items
    query = from(e in "email_deliveries", prefix: "messaging", where: e.delivery_id == ^id)

    assert {1, nil} =
             run(fn ->
               Repo.update_all(query, set: [slot: %{"frequency" => "ok", "due_at" => 10}])
             end)

    assert {:error, :invalid_persisted_delivery} = run(fn -> invoke(ctx, attempt) end)

    assert {1, nil} =
             run(fn ->
               Repo.update_all(query, set: [slot: %{"frequency" => "daily", "due_at" => 10}])
             end)

    attempts = from(a in "email_attempts", prefix: "messaging", where: a.account == ^ctx.account)
    message = Map.put(attempt.message, "ok", "unexpected")
    assert {1, nil} = run(fn -> Repo.update_all(attempts, set: [message: message]) end)

    assert {:error, :invalid_persisted_delivery} =
             run(fn -> Store.observe({attempt.identity, {:accepted, "receipt"}}) end)

    assert [{"unknown", 1, _}] = delivery_state([id])
    assert [] == Agent.get(ctx.ledger, & &1)
  end

  defp wait_closing(ledger, deadline) do
    unless Agent.get(ledger, & &1.closing) do
      assert System.monotonic_time(:millisecond) < deadline
      Process.sleep(10)
      wait_closing(ledger, deadline)
    end
  end

  defp backend_pid do
    Repo.one!(
      from(a in "pg_stat_activity", where: a.pid == fragment("pg_backend_pid()"), select: a.pid)
    )
  end

  defp await_blocked(waiting, holding, deadline) do
    blockers =
      Repo.one!(
        from(a in "pg_stat_activity",
          where: a.pid == ^waiting,
          select: fragment("pg_blocking_pids(?)", a.pid)
        )
      )

    unless holding in blockers do
      assert System.monotonic_time(:millisecond) < deadline
      Process.sleep(10)
      await_blocked(waiting, holding, deadline)
    end
  end

  defp fact_id(id) do
    Repo.one!(
      from(d in "notice_deliveries", prefix: "messaging", where: d.id == ^id, select: d.notice_id)
    )
  end

  defp delivery_state(ids) do
    run(fn ->
      Repo.all(
        from(d in "notice_deliveries",
          prefix: "messaging",
          join: e in "email_deliveries",
          prefix: "messaging",
          on: e.delivery_id == d.id,
          where: d.id in ^ids,
          select: {d.state, d.generation, e.due_at}
        )
      )
    end)
  end

  defp package(ctx, size) do
    package_for(ctx, for(_ <- 1..size, do: fact(ctx)))
  end

  defp package_for(ctx, notices) do
    ids =
      for notice <- notices do
        {:ok, id} = run(fn -> Store.plan(notice, "shared", 1, ctx.route, %{daily: 10}) end)
        id
      end

    {:ok, claim} = run(fn -> Store.claim(ids, "worker", 10, true) end)
    {:ok, %{attempt: attempt}} = run(fn -> freeze(ctx, claim) end)
    attempt
  end

  defp freeze(ctx, claim, now \\ 10, on_lock \\ fn -> :ready end) do
    identity =
      ctx[:identity] || {:email, ctx.account, String.replace(Ecto.UUID.generate(), "-", ""), 1}

    proofs =
      Map.new(claim.revisions, fn {id, revision} ->
        {id, %{revision: revision, continuity: 1, reasons: %{mention: :eligible}}}
      end)

    Store.freeze(claim, identity, "request", fn ->
      on_lock.()

      %{
        channel_enabled: true,
        now: now,
        proofs: proofs,
        routes: Map.new(proofs, fn {id, _} -> {id, ctx.route} end)
      }
    end)
  end

  defp invoke(ctx, attempt) do
    Store.invoke(attempt.identity, fn -> evidence(ctx, attempt) end, fn message ->
      Agent.update(ctx.ledger, &[message | &1])
      true
    end)
  end

  defp evidence(ctx, attempt) do
    %{
      owner: "worker",
      request_ref: "request",
      channel_enabled: true,
      continuous_eligibility: true,
      first_call_valid: true,
      message: attempt.message,
      continuity: attempt.continuity,
      routes: Map.new(attempt.items, &{&1, ctx.route})
    }
  end

  defp fact(ctx, occurrence \\ Ecto.UUID.generate()) do
    run(fn ->
      timestamp = DateTime.utc_now(:second)

      row = %{
        recipient_id: ctx.recipient,
        scope_type: "shared",
        scope_ref: 0,
        occurrence_type: "publication",
        occurrence_ref: occurrence,
        occurred_at: timestamp,
        inserted_at: timestamp,
        updated_at: timestamp
      }

      {1, [%{id: id}]} =
        Repo.insert_all("notice_facts", [row], prefix: "messaging", returning: [:id])

      Agent.update(ctx.notices, &[id | &1])
      id
    end)
  end

  defp race(fun) do
    results =
      1..2
      |> Task.async_stream(fn _ -> run(fun) end, timeout: 10_000)
      |> Enum.map(fn {:ok, result} -> result end)

    assert Enum.count(results, &match?({:error, _}, &1)) == 1
    for {:ok, value} <- results, do: value
  end

  defp run(fun), do: Sandbox.unboxed_run(Repo, fun)
end
