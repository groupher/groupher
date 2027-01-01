defmodule GroupherServer.Test.Messaging.NotificationScanTest do
  @moduledoc "MSG3 固定游标、授权修订和扫描回收对照。"

  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.Messaging
  alias Messaging.{NotificationAuthority, NotificationRead, NotificationScan, NotificationStore}

  @prefix "messaging"
  @time ~U[2026-12-26 00:00:00.000000Z]

  defp article_uuid(index), do: Ecto.UUID.load!(<<index::128>>)

  setup do
    {:ok, user} = db_insert(:user)
    {:ok, actor} = db_insert(:user)

    event = %{
      recipient_id: user.id,
      actor_id: actor.id,
      scope: {:binding, 101},
      source: {:upvote, "1", :article, article_uuid(1)},
      occurred_at: @time,
      proof: :confirmed
    }

    %{event: event, owner: user.id}
  end

  test "扫描保留最早的请求到期时间，过期后不复用版本证明" do
    now = DateTime.to_unix(DateTime.utc_now(), :microsecond)
    old = now - 1
    later = now + 60_000_000
    future = %{"request_expires_at" => later, "binding:17" => 1}
    earlier = %{"request_expires_at" => old, "42" => 2}

    assert {:ok, %{"request_expires_at" => ^old, "binding:17" => 1, "42" => 2} = proof} =
             NotificationAuthority.merge_all(%{}, %{1 => future, 2 => earlier})

    authorize = fn :versions, versions ->
      assert versions == %{"binding:17" => 1}
      {:ok, :current}
    end

    assert {:ok, :current} = NotificationAuthority.validate(authorize, future)
    assert {:error, :stale_scan} = NotificationAuthority.validate(authorize, proof)
  end

  test "固定上界扫描跨批归并，持续追加不阻塞本轮，刷新才纳入新增", %{event: event, owner: owner} do
    facts =
      for id <- 1..20 do
        target = rem(id, 5) + 1

        %{
          event
          | source: {:upvote, to_string(id), :article, article_uuid(target)},
            occurred_at: DateTime.add(@time, id)
        }
      end

    assert {:ok, _} = NotificationStore.create_batch(facts)
    first = page(owner, nil, 1, 3)
    assert %{entries: [], complete: false, continuation: token} = first

    assert {:ok, [:created]} =
             NotificationStore.create_batch([
               %{event | source: {:upvote, "21", :article, article_uuid(6)}}
             ])

    {rows, sizes} = collect(owner, token, 1, 3, [], [byte_size(token)])
    assert length(rows) == 5
    assert length(Enum.uniq_by(rows, & &1.id)) == 5
    assert Enum.map(rows, &DateTime.diff(&1.activity_at, @time)) == [20, 19, 18, 17, 16]
    assert Enum.max(sizes) < 384
    assert length(Enum.uniq(sizes)) <= 2
    assert 5 == count("inbox_scan_entries", owner)

    assert 5 ==
             Repo.aggregate(
               from(a in "inbox_scan_actors",
                 join: s in "inbox_scans",
                 on: s.id == a.scan_id,
                 where: s.recipient_id == ^owner
               ),
               :count,
               prefix: @prefix
             )

    assert %{entries: refreshed, complete: true} = page(owner, nil, 10, 50)
    assert length(refreshed) == 6

    assert {:error, :unavailable} =
             NotificationScan.page(owner, "notification", 1, 10, 5, token, &access/1)
  end

  test "未知权限拒绝推进，旧工作失效，新工作无需等待旧工作清除", %{event: event, owner: owner} do
    assert {:ok, _} =
             NotificationStore.create_batch([
               event,
               %{event | source: {:upvote, "2", :article, article_uuid(2)}}
             ])

    first = page(owner, nil, 1, 1)

    assert {:error, :unavailable} =
             NotificationScan.page(owner, "notification", 1, 1, 1, first.continuation, fn _ ->
               {:ok, :unknown}
             end)

    assert count("inbox_scan_entries", owner) == 1
    assert {:ok, :hidden} = NotificationStore.visibility(%{event | proof: :hidden})

    assert {:error, :unavailable} =
             NotificationScan.page(owner, "notification", 1, 1, 1, first.continuation, &access/1)

    assert %{entries: [], continuation: second} = page(owner, nil, 1, 1)
    assert {:ok, :visible} = NotificationStore.visibility(%{event | proof: :visible})

    assert {:error, :unavailable} =
             NotificationScan.page(owner, "notification", 1, 1, 1, second, &access/1)

    assert %{entries: [], continuation: third} = page(owner, nil, 1, 1)
    assert {:ok, :withdrawn} = NotificationStore.withdraw(%{event | proof: :withdrawn})

    assert {:error, :unavailable} =
             NotificationScan.page(owner, "notification", 1, 1, 1, third, &access/1)

    # 单批预算只够清掉一个子项，仍需背压。后续调用继承已提交的清理进度。
    for _ <- 1..2 do
      assert {:error, :backpressure} =
               NotificationScan.page(owner, "notification", 1, 1, 1, nil, &access/1)

      assert count("inbox_scans", owner) == 3
    end

    assert %{entries: [_], complete: true} = page(owner, nil, 2, 5)
  end

  test "背压回收只结算失效工作，保留当前引用和已提交标读计数", %{event: event, owner: owner} do
    operation = batch_prepare(event, owner)
    assert {:ok, :invalidated} = NotificationScan.invalidate(owner, DateTime.utc_now())

    for _ <- 1..2 do
      assert %{pending: true} = page(owner, nil, 1, 1)
      assert {:ok, :invalidated} = NotificationScan.invalidate(owner, DateTime.utc_now())
    end

    for _ <- 1..2 do
      assert {:error, :backpressure} =
               NotificationScan.page(owner, "notification", 1, 1, 500, nil, &access/1)
    end

    assert %{pending: true, continuation: cursor} = page(owner, nil, 1, 500)
    assert %{entries: [%{read_ref: ref}]} = page(owner, cursor, 1, 500)

    assert {:ok, %{state: :partial, affected_count: 500}} =
             NotificationRead.all(owner, "notification", operation, &access/1)

    assert {:ok, _} = NotificationRead.confirm(owner, ref, &access/1)
  end

  test "过期工作禁止续查，分批删除归约行后释放", %{event: event, owner: owner} do
    second = %{event | source: {:upvote, "2", :article, article_uuid(1)}}
    assert {:ok, [:created, :created]} = NotificationStore.create_batch([event, second])
    first = page(owner, nil, 1, 1)
    row = from(s in "inbox_scans", where: s.recipient_id == ^owner)

    assert {1, _} =
             Repo.update_all(row, [set: [expires_at: DateTime.add(DateTime.utc_now(), -60)]],
               prefix: @prefix
             )

    assert {:error, :unavailable} =
             NotificationScan.page(owner, "notification", 1, 1, 1, first.continuation, &access/1)

    assert {:ok, 1} = NotificationScan.cleanup(owner, "notification", 1)
    assert {:ok, 1} = NotificationScan.cleanup(owner, "notification", 1)
    assert {:ok, 0} = NotificationScan.cleanup(owner, "notification", 1)
    assert {:ok, :empty} = NotificationScan.cleanup(owner, "notification", 1)
    assert count("inbox_scans", owner) == 0
    assert {:ok, [_]} = NotificationStore.page(owner, 10)
  end

  test "已撤销锚点和原权限修订都不能确认后续成员", %{event: event, owner: owner} do
    second = %{event | source: {:upvote, "2", :article, article_uuid(1)}}
    assert {:ok, _} = NotificationStore.create_batch([event, second])
    assert {:ok, [%{id: id}]} = NotificationStore.page(owner, 10)
    assert {:ok, ref} = NotificationRead.reference(owner, id, &access/1)

    assert {:error, :unavailable} =
             NotificationRead.confirm(owner, ref, fn _ -> {:error, :unknown} end)

    assert {:error, :unavailable} =
             NotificationRead.confirm(owner, ref, fn ids -> {:ok, 2, MapSet.new(ids)} end)

    assert {:ok, :withdrawn} = NotificationStore.withdraw(%{second | proof: :withdrawn})
    assert {:error, :unavailable} = NotificationRead.confirm(owner, ref, &access/1)
    assert {:ok, %{notification: 1}} = NotificationRead.summary(owner)
    assert {:ok, current} = NotificationRead.reference(owner, id, &access/1)
    assert {:ok, 1} = NotificationRead.confirm(owner, current, &access/1)
    assert {:ok, %{notification: 0}} = NotificationRead.summary(owner)
  end

  test "原订阅终止与整体撤除均令旧扫描失效", %{event: event, owner: owner} do
    proof = %{role: :proven, authorized: true, revoked: false, inbox: {2, 2}, email: nil}
    source = {:comment, 1, :reply, 2, %{{:reply, "r1"} => proof, {:subscription, "s1"} => proof}}
    reply = %{event | source: source}
    assert {:ok, [:created, :created]} = NotificationStore.create_batch([reply, event])
    cursor = page(owner, nil, 1, 1).continuation

    assert {:ok, :withdrawn} =
             NotificationStore.withdraw_subscription(
               %{reply | proof: :subscription_withdrawn},
               "s1"
             )

    assert {:error, :unavailable} =
             NotificationScan.page(owner, "notification", 1, 1, 1, cursor, &access/1)

    assert {:ok, [%{unread: true}, %{unread: true}]} = NotificationStore.page(owner, 10)
    next = page(owner, nil, 1, 1).continuation
    assert {:ok, :withdrawn} = NotificationStore.withdraw(%{reply | proof: :withdrawn})
    assert {:ok, :withdrawn} = NotificationStore.withdraw(%{event | proof: :withdrawn})

    assert {:error, :unavailable} =
             NotificationScan.page(owner, "notification", 1, 1, 1, next, &access/1)

    assert {:ok, %{notification: 0}} = NotificationRead.summary(owner)
  end

  test "批量撤销已有订阅后旧游标失效，保留互动与原授权代次", %{event: event, owner: owner} do
    proof = %{role: :proven, authorized: true, revoked: false, inbox: {3, 3}, email: nil}
    active = %{{:reply, "r1"} => proof, {:subscription, "s1"} => proof}
    fact = %{event | source: {:comment, 1, :reply, 2, active}}
    assert {:ok, _} = NotificationStore.create_batch([fact, event])
    old = page(owner, nil, 1, 1)
    ended = Map.put(active, {:subscription, "s1"}, %{proof | revoked: true})

    assert {:ok, [:updated]} =
             NotificationStore.create_batch([%{fact | source: {:comment, 1, :reply, 2, ended}}])

    assert {:error, :unavailable} =
             NotificationScan.page(owner, "notification", 1, 1, 1, old.continuation, &access/1)

    assert {:ok, [:replayed]} = NotificationStore.create_batch([fact])
    assert {:ok, %{notification: 2}} = NotificationRead.summary(owner)
    assert %{entries: [_, _]} = page(owner, nil, 10, 10)
  end

  test "组转 Single 后旧引用不能读掉新流，同一 Single 换流继续有效", %{event: event, owner: owner} do
    proof = %{role: :proven, authorized: true, revoked: false, inbox: {1, 1}, email: nil}
    reply = %{{:reply, "r1"} => proof}
    fact = %{event | source: {:comment, 1, :reply, 2, reply}}
    assert {:ok, [:created]} = NotificationStore.create_batch([fact])
    assert {:ok, [%{id: group}]} = NotificationStore.page(owner, 10)
    assert {:ok, original} = NotificationRead.reference(owner, group, &access/1)
    full = Map.put(reply, {:mention, Ecto.UUID.generate()}, proof)

    assert {:ok, :mention} =
             NotificationStore.reconcile(%{fact | source: {:comment, 1, :reply, 2, full}})

    assert {:error, :unavailable} = NotificationRead.confirm(owner, original, &access/1)
    assert {:ok, [%{id: single}]} = NotificationStore.page(owner, 10, "mention")
    assert {:ok, ref} = NotificationRead.reference(owner, single, &access/1)

    revoked =
      Map.new(full, fn {key, value} -> {key, %{value | revoked: elem(key, 0) == :mention}} end)

    assert {:ok, :notification} =
             NotificationStore.reconcile(%{fact | source: {:comment, 1, :reply, 2, revoked}})

    assert {:error, :identity_conflict} =
             NotificationStore.reconcile(%{fact | source: {:comment, 1, :reply, 3, revoked}})

    assert {:error, :identity_conflict} =
             NotificationStore.reconcile(%{fact | actor_id: event.actor_id + 1})

    assert {:error, :identity_conflict} =
             NotificationStore.reconcile(%{fact | occurred_at: DateTime.add(@time, 1)})

    for _ <- 1..3 do
      key = {:mention, Ecto.UUID.generate()}
      next = Map.put(reply, key, proof)

      assert {:ok, :mention} =
               NotificationStore.reconcile(%{fact | source: {:comment, 1, :reply, 2, next}})

      assert {:ok, [%{id: ^single}]} = NotificationStore.page(owner, 10, "mention")
      assert {:ok, [:replayed, :replayed]} = NotificationStore.create_batch([fact, fact])
      revoked = Map.put(reply, key, %{proof | revoked: true})

      assert {:ok, :notification} =
               NotificationStore.reconcile(%{fact | source: {:comment, 1, :reply, 2, revoked}})

      assert {:ok, [%{id: ^single, shape: "single"}]} = NotificationStore.page(owner, 10)
    end

    assert count("message_members", owner) == 2
    # 构造另一条历史入组记录，检验读取理由时不会与每次入组相乘。
    past =
      from(m in "messages",
        where: m.id == ^group,
        select:
          map(m, [
            :recipient_id,
            :scope_type,
            :scope_ref,
            :shape,
            :stream,
            :group_type,
            :target_type,
            :target_ref,
            :latest_generation,
            :read_through,
            :closed_at,
            :inserted_at,
            :updated_at
          ])
      )

    assert {1, [%{id: older}]} =
             Repo.insert_all("messages", past, prefix: @prefix, returning: [:id])

    member =
      from(m in "message_members",
        where: m.message_id == ^group,
        select:
          map(m, [
            :recipient_id,
            :scope_type,
            :scope_ref,
            :shape,
            :notice_id,
            :generation,
            :actor_id,
            :occurred_at,
            :active,
            :visible,
            :inserted_at,
            :updated_at
          ])
      )

    original_member = Repo.one!(member, prefix: @prefix)

    assert {1, _} =
             Repo.insert_all("message_members", [Map.put(original_member, :message_id, older)],
               prefix: @prefix
             )

    assert {:ok, [:replayed, :replayed]} = NotificationStore.create_batch([fact, fact])

    assert {:ok, :notification} =
             NotificationStore.reconcile(%{fact | source: {:comment, 1, :reply, 2, revoked}})

    assert {:ok, [%{id: ^single, shape: "single"}]} = NotificationStore.page(owner, 10)
    assert {:ok, 1} = NotificationRead.confirm(owner, ref, &access/1)
    assert {:ok, %{notification: 0, mention: 0}} = NotificationRead.summary(owner)
    assert {:ok, :withdrawn} = NotificationStore.withdraw(%{fact | proof: :withdrawn})
    assert {:error, :unavailable} = NotificationRead.confirm(owner, ref, &access/1)
  end

  test "跨批完整覆盖后大组可读，新增后旧证明失效，重建只确认所见", %{event: event, owner: owner} do
    events =
      for id <- 1..501, do: %{event | source: {:upvote, to_string(id), :article, article_uuid(1)}}

    assert {:ok, _} = NotificationStore.create_batch(events)
    first = page(owner, nil, 10, 500)
    assert %{entries: [], complete: false} = first

    assert {:error, :unavailable} =
             NotificationRead.page(owner, "notification", 10, nil, 1, &access/1)

    assert {:error, :unavailable} =
             NotificationScan.page(owner, "notification", 1, 10, 500, first.continuation, fn
               [] -> access([])
               _ -> {:error, :unknown}
             end)

    assert {:error, :unavailable} =
             NotificationRead.all(owner, "notification", Ecto.UUID.generate(), &access/1)

    assert %{entries: [%{id: id}]} = page(owner, first.continuation, 10, 500)

    assert {:ok, %{notification: 1, mention: 0}} =
             NotificationRead.checked_summary(owner, 1, &access/1)

    assert {:error, :unavailable} =
             NotificationRead.checked_summary(owner, 1, fn _ -> {:error, :unknown} end)

    assert {:ok, %{entries: [%{actor_count: 1, read_ref: ref}]}} =
             NotificationRead.page(owner, "notification", 10, nil, 1, &access/1)

    assert {:ok, _} = NotificationRead.reference(owner, id, &access/1)

    assert {:ok, [:created]} =
             NotificationStore.create_batch([
               %{event | source: {:upvote, "502", :article, article_uuid(1)}}
             ])

    assert {:error, :unavailable} = NotificationRead.confirm(owner, ref, &access/1)
    next = page(owner, nil, 10, 500)
    assert %{entries: [%{id: ^id}]} = page(owner, next.continuation, 10, 500)
    assert {:ok, 1} = NotificationRead.confirm(owner, ref, &access/1)
    assert {:ok, %{notification: 1}} = NotificationRead.summary(owner)
    third = page(owner, nil, 10, 500)
    assert %{entries: [%{id: ^id}]} = page(owner, third.continuation, 10, 500)
    assert {:ok, 1} = NotificationRead.all(owner, "notification", Ecto.UUID.generate(), &access/1)
    assert {:ok, %{notification: 0}} = NotificationRead.summary(owner)
  end

  test "首段和尾段失权只降级对应展示，其他大组可独立读取和确认", %{event: event, owner: owner} do
    events =
      for id <- 1..505 do
        target =
          cond do
            id in [1, 503] -> 1
            id in [2, 504] -> 2
            id == 505 -> 3
            true -> 4
          end

        %{event | source: {:upvote, to_string(id), :article, article_uuid(target)}}
      end

    for batch <- [Enum.take(events, 2), Enum.slice(events, 2, 501), Enum.drop(events, 503)] do
      assert {:ok, _} = NotificationStore.create_batch(batch)
    end

    denied =
      Repo.all(
        from(m in "message_members",
          join: n in "notice_facts",
          on: n.id == m.notice_id,
          where: m.recipient_id == ^owner and n.occurrence_ref in ["1", "504", "505"],
          select: m.notice_id
        ),
        prefix: @prefix
      )

    assert length(denied) == 3
    denied = MapSet.new(denied)
    verify = fn ids -> {:ok, 1, MapSet.difference(MapSet.new(ids), denied)} end

    assert {:ok, %{continuation: token}} =
             NotificationScan.page(owner, "notification", 1, 10, 500, nil, verify)

    assert {:ok, %{entries: rows}} =
             NotificationScan.page(owner, "notification", 1, 10, 500, token, verify)

    assert length(rows) == 3
    assert {:ok, messages} = NotificationStore.page(owner, 10)
    by_target = Map.new(messages, &{&1.target_ref, &1.id})

    for target <- 1..3 do
      assert {:error, :unavailable} =
               NotificationRead.reference(owner, by_target[article_uuid(target)], verify)
    end

    assert {:ok, ref} = NotificationRead.reference(owner, by_target[article_uuid(4)], verify)

    assert {:error, :unavailable} =
             NotificationRead.confirm(owner, ref, fn _ -> {:error, :unknown} end)

    assert {:ok, 1} = NotificationRead.confirm(owner, ref, verify)
    assert {:ok, %{notification: 3}} = NotificationRead.summary(owner)
  end

  test "全分类分批标读保留首次边界，续读和完成重放不吞掉新增", %{event: event, owner: owner} do
    operation = batch_prepare(event, owner)
    assert {:ok, %{notification: 1}} = NotificationRead.summary(owner)
    assert {:ok, %{notification: 1}} = NotificationRead.checked_summary(owner, 1, &access/1)
    assert {:ok, :empty} = NotificationScan.cleanup(owner, "notification", 500)

    assert {:error, :operation_conflict} =
             NotificationRead.all(owner, "mention", operation, &access/1)

    assert {:error, :unavailable} =
             NotificationRead.all(owner, "notification", operation, fn _ -> {:error, :unknown} end)

    assert {:ok, [:created]} =
             NotificationStore.create_batch([
               %{event | source: {:upvote, "502", :article, article_uuid(501)}}
             ])

    assert {:ok, 501} = NotificationRead.all(owner, "notification", operation, &access/1)
    assert {:ok, 501} = NotificationRead.all(owner, "notification", operation, &access/1)
    assert {:ok, %{notification: 1}} = NotificationRead.summary(owner)
    assert {:ok, 1} = NotificationRead.all(owner, "notification", Ecto.UUID.generate(), &access/1)
    assert {:ok, %{notification: 0}} = NotificationRead.summary(owner)
  end

  test "分批间撤权后不能扩大原操作，过期工作可回收", %{event: event, owner: owner} do
    operation = batch_prepare(event, owner)
    assert {:ok, :hidden} = NotificationStore.visibility(%{event | proof: :hidden})

    partial = {:ok, %{state: :partial, affected_count: 500}}
    assert NotificationRead.all(owner, "notification", operation, &access/1) == partial

    assert {:ok, :visible} = NotificationStore.visibility(%{event | proof: :visible})

    assert NotificationRead.all(owner, "notification", operation, &access/1) == partial

    assert {:ok, %{notification: 1}} = NotificationRead.summary(owner)
    assert {:ok, 500} = NotificationScan.cleanup(owner, "notification", 500)
    assert {:ok, 500} = NotificationScan.cleanup(owner, "notification", 500)
    assert {:ok, 2} = NotificationScan.cleanup(owner, "notification", 500)

    assert NotificationRead.all(owner, "notification", operation, &access/1) == partial
  end

  test "处理中断过期后保留已完成部分及原操作防重", %{event: event, owner: owner} do
    operation = batch_prepare(event, owner)

    assert {1, _} =
             Repo.update_all(
               from(s in "inbox_scans", where: s.recipient_id == ^owner and s.state == "reading"),
               [set: [expires_at: @time]],
               prefix: @prefix
             )

    assert {:ok, 500} = NotificationScan.cleanup(owner, "notification", 500)
    assert {:ok, 500} = NotificationScan.cleanup(owner, "notification", 500)
    assert {:ok, 2} = NotificationScan.cleanup(owner, "notification", 500)

    receipt =
      Repo.one!(
        from(r in "read_receipts",
          where: r.recipient_id == ^owner and r.operation_ref == ^Ecto.UUID.dump!(operation),
          select:
            map(r, [:interrupted, :completed_at, :scan_id, :after_message_id, :affected_count])
        ),
        prefix: @prefix
      )

    assert %{
             interrupted: true,
             completed_at: %DateTime{},
             scan_id: nil,
             after_message_id: nil,
             affected_count: 500
           } = receipt

    assert {:ok, 1} = NotificationRead.all(owner, "notification", Ecto.UUID.generate(), &access/1)

    assert {:ok, %{state: :partial, affected_count: 500}} =
             NotificationRead.all(owner, "notification", operation, fn _ ->
               flunk("终态重放无需读取当前授权或消息")
             end)

    assert {:error, :operation_conflict} =
             NotificationRead.all(owner, "mention", operation, &access/1)

    assert {:ok, %{notification: 0}} = NotificationRead.summary(owner)
  end

  test "授权暂缺可重试，明确禁止剩余展示时只返回已提交计数", %{event: event, owner: owner} do
    operation = batch_prepare(event, owner)

    temporary = fn
      [] -> access([])
      [_] -> {:error, :unknown}
    end

    assert {:error, :unavailable} =
             NotificationRead.all(owner, "notification", operation, temporary)

    denied = fn ids ->
      {:ok, revision, _} = access(ids)
      {:ok, revision, MapSet.new()}
    end

    assert {:ok, %{state: :partial, affected_count: 500}} =
             NotificationRead.all(owner, "notification", operation, denied)

    assert {:ok, %{state: :partial, affected_count: 500}} =
             NotificationRead.all(owner, "notification", operation, &access/1)

    assert {:ok, %{notification: 1}} = NotificationRead.summary(owner)
  end

  test "授权修订在批次间变化时不读取剩余展示", %{event: event, owner: owner} do
    operation = batch_prepare(event, owner)

    changed = fn
      [] ->
        {:ok, revision, empty} = access([])
        {:ok, revision + 1, empty}

      _ ->
        flunk("旧扫描不能继续查询授权明细")
    end

    assert {:ok, %{state: :partial, affected_count: 500}} =
             NotificationRead.all(owner, "notification", operation, changed)

    assert {:ok, %{state: :partial, affected_count: 500}} =
             NotificationRead.all(owner, "notification", operation, &access/1)

    assert {:ok, %{notification: 1}} = NotificationRead.summary(owner)
  end

  test "两设备交错确认只推进所见，隐藏恢复不重放旧计数", %{event: event, owner: owner} do
    assert {:ok, [:created]} = NotificationStore.create_batch([event])
    assert {:ok, [%{id: id}]} = NotificationStore.page(owner, 10)
    assert {:ok, first} = NotificationRead.reference(owner, id, &access/1)
    next = %{event | source: {:upvote, "2", :article, article_uuid(1)}}
    assert {:ok, [:created]} = NotificationStore.create_batch([next])
    assert {:ok, second} = NotificationRead.reference(owner, id, &access/1)
    assert {:ok, 1} = NotificationRead.confirm(owner, first, &access/1)
    assert {:ok, 0} = NotificationRead.confirm(owner, first, &access/1)
    assert {:ok, :hidden} = NotificationStore.visibility(%{next | proof: :hidden})
    assert {:error, :unavailable} = NotificationRead.confirm(owner, second, &access/1)
    assert {:ok, %{notification: 0}} = NotificationRead.summary(owner)
    assert {:ok, :visible} = NotificationStore.visibility(%{next | proof: :visible})
    assert {:ok, %{notification: 1}} = NotificationRead.summary(owner)
    assert {:ok, 1} = NotificationRead.confirm(owner, second, &access/1)
    assert {:ok, 0} = NotificationRead.confirm(owner, first, &access/1)
    assert {:ok, 0} = NotificationRead.confirm(owner, second, &access/1)
    assert {:ok, %{notification: 0}} = NotificationRead.summary(owner)
  end

  test "等价重放保留进行中的操作", %{event: event, owner: owner} do
    proof = %{role: :proven, authorized: true, revoked: false, inbox: {1, 1}, email: nil}
    reasons = %{{:reply, "r1"} => proof}
    fact = %{event | source: {:comment, 1, :reply, 9, reasons}}
    assert {:ok, :notification} = NotificationStore.reconcile(fact)
    operation = batch_prepare(event, owner, 500)
    assert {:ok, :notification} = NotificationStore.reconcile(fact)
    assert {:ok, 501} = NotificationRead.all(owner, "notification", operation, &access/1)
    assert {:ok, 501} = NotificationRead.all(owner, "notification", operation, &access/1)
    assert {:ok, %{notification: 0}} = NotificationRead.summary(owner)
  end

  test "补充独立依据使进行中的旧标读失效，保留已提交部分", %{event: event, owner: owner} do
    proof = %{role: :proven, authorized: true, revoked: false, inbox: {1, 1}, email: nil}
    reasons = %{{:reply, "r1"} => proof}
    fact = %{event | source: {:comment, 1, :reply, 9, reasons}}
    assert {:ok, :notification} = NotificationStore.reconcile(fact)
    operation = batch_prepare(event, owner, 500)
    updated = Map.put(reasons, {:subscription, "s1"}, proof)

    assert {:ok, :notification} =
             NotificationStore.reconcile(%{fact | source: {:comment, 1, :reply, 9, updated}})

    assert {:ok, %{state: :partial, affected_count: 500}} =
             NotificationRead.all(owner, "notification", operation, &access/1)

    assert {:ok, %{notification: 1}} = NotificationRead.summary(owner)
    assert {:ok, 1} = NotificationRead.all(owner, "notification", Ecto.UUID.generate(), &access/1)

    assert {:ok, %{state: :partial, affected_count: 500}} =
             NotificationRead.all(owner, "notification", operation, &access/1)
  end

  test "摘要拒绝跨分类修订变化和最后一次核验失效", %{event: event, owner: owner} do
    assert {:ok, [:created]} = NotificationStore.create_batch([event])
    proof = %{role: :proven, authorized: true, revoked: false, inbox: {1, 1}, email: nil}
    mention = %{{:mention, Ecto.UUID.generate()} => proof}

    assert {:ok, :mention} =
             NotificationStore.reconcile(%{event | source: {:comment, 1, :reply, 9, mention}})

    first =
      Repo.one!(
        from(n in "notice_facts",
          where: n.recipient_id == ^owner and n.occurrence_type == "comment",
          select: n.id
        ),
        prefix: @prefix
      )

    changes = fn ids ->
      revision = if ids == [] or ids == [first], do: 1, else: 2
      {:ok, revision, MapSet.new(ids)}
    end

    assert {:error, :unavailable} = NotificationRead.checked_summary(owner, 10, changes)

    assert {:error, :unavailable} =
             NotificationRead.checked_summary(owner, 10, fn ids -> {:ok, MapSet.new(ids)} end)

    Process.put(:last_summary_check, false)

    late = fn ids ->
      if ids != [] and ids != [first], do: Process.put(:last_summary_check, true)
      revision = if ids == [] and Process.get(:last_summary_check), do: 2, else: 1
      {:ok, revision, MapSet.new(ids)}
    end

    assert {:error, :unavailable} = NotificationRead.checked_summary(owner, 10, late)

    assert {:ok, %{mention: 1, notification: 1}} =
             NotificationRead.checked_summary(owner, 10, &access/1)
  end

  defp batch_prepare(event, owner, total \\ 501) do
    for range <- Enum.chunk_every(1..total, 100) do
      batch =
        for id <- range,
            do: %{event | source: {:upvote, to_string(id), :article, article_uuid(id)}}

      assert {:ok, _} = NotificationStore.create_batch(batch)
    end

    first = page(owner, nil, 10, 500)
    assert %{entries: [_ | _]} = page(owner, first.continuation, 10, 500)
    assert {:ok, %{notification: 501}} = NotificationRead.checked_summary(owner, 500, &access/1)
    operation = Ecto.UUID.generate()

    assert {:ok, %{state: :pending, affected_count: 500}} =
             NotificationRead.all(owner, "notification", operation, &access/1)

    operation
  end

  defp page(owner, cursor, limit, batch) do
    {:ok, result} =
      NotificationScan.page(owner, "notification", 1, limit, batch, cursor, &access/1)

    result
  end

  defp collect(owner, cursor, limit, batch, rows, sizes) when length(sizes) <= 20 do
    result = page(owner, cursor, limit, batch)

    if result.complete do
      {rows ++ result.entries, sizes}
    else
      collect(owner, result.continuation, limit, batch, rows ++ result.entries, [
        byte_size(result.continuation) | sizes
      ])
    end
  end

  defp access(ids), do: {:ok, 1, MapSet.new(ids)}

  defp count(table, owner) do
    Repo.aggregate(from(row in table, where: row.recipient_id == ^owner), :count, prefix: @prefix)
  end
end
