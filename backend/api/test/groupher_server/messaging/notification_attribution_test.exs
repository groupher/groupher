defmodule GroupherServer.Test.Messaging.NotificationAttributionTest do
  @moduledoc "MSG4.4a 夹具。原始发生、权限与渠道代次由测试构造，使用实际站内持久化与读写。"

  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.Messaging
  alias Messaging.{NotificationRead, NotificationStore, NotificationWait}

  @prefix "messaging"
  @allowed %{role: :proven, authorized: true, revoked: false, inbox: {3, 3}, email: nil}
  @closed %{@allowed | inbox: nil}
  @email %{@closed | email: {7, 7}}
  @subscription {:subscription, "match-a"}
  @orders [
    [:direct, :mention, :subscription],
    [:direct, :subscription, :mention],
    [:mention, :subscription, :direct],
    [:mention, :direct, :subscription],
    [:subscription, :direct, :mention],
    [:subscription, :mention, :direct]
  ]

  setup do
    {:ok, actor} = db_insert(:user)
    {:ok, owner} = db_insert(:user)

    event = %{
      recipient_id: owner.id,
      actor_id: actor.id,
      occurred_at: DateTime.utc_now(),
      scope: {:binding, 17},
      target_ref: Ecto.UUID.generate(),
      source: nil,
      proof: :confirmed
    }

    %{owner: owner.id, event: event, mention: {:mention, Ecto.UUID.generate()}}
  end

  test "评论和回复分别枚举八种资格与六种 Listener 排列，只按完整证据展示", ctx do
    cases =
      for role <- [:reply, :comment], mask <- 0..7, order <- @orders, do: {role, mask, order}

    for {{role, mask, order}, id} <- Enum.with_index(cases, 1) do
      direct = {role, "direct-#{id}"}

      evidence = %{
        direct => channel(mask, 1),
        ctx.mention => channel(mask, 2),
        @subscription => channel(mask, 4)
      }

      target = if role == :comment, do: Ecto.UUID.generate(), else: id
      event = %{ctx.event | source: {:comment, id, role, target, evidence}}

      expected =
        cond do
          evidence[ctx.mention].inbox -> :mention
          evidence[direct].inbox -> :notification
          evidence[@subscription].inbox -> :notification
          true -> :withdrawn
        end

      # 三个 Listener 均使用同一份已知的 CMS 角色，订阅匹配仅在订阅交接后出现。
      Enum.reduce(order, Map.delete(evidence, @subscription), fn source, reasons ->
        reasons = if source == :subscription, do: evidence, else: reasons

        assert {:ok, _} =
                 NotificationStore.reconcile(%{
                   event
                   | source: {:comment, id, role, target, reasons}
                 })

        reasons
      end)

      assert {:ok, ^expected} = NotificationStore.reconcile(event)
      assert {:ok, ^expected} = NotificationStore.reconcile(event)
      rows = members(ctx.owner, to_string(id))

      if expected == :withdrawn do
        assert rows == []
      else
        assert [%{id: message, stream: stream, shape: shape, unread: true}] = rows
        assert stream == to_string(expected)

        assert shape ==
                 if(expected == :mention or is_nil(evidence[direct].inbox),
                   do: "single",
                   else: "group"
                 )

        assert {:ok, ref} = NotificationRead.reference(ctx.owner, message, &access/1)
        assert {:ok, 1} = NotificationRead.confirm(ctx.owner, ref, &access/1)
        assert {:ok, 0} = NotificationRead.confirm(ctx.owner, ref, &access/1)
        assert {:ok, ^expected} = NotificationStore.reconcile(event)
      end

      assert {:ok, %{mention: 0, notification: 0}} = NotificationRead.summary(ctx.owner)
    end
  end

  test "同一 P1 与三条 Match 共享一行，已读后提及撤销、退订和旧重放均保留阅读", ctx do
    matching = %{
      @subscription => @allowed,
      {:subscription, "match-b"} => @allowed,
      {:subscription, "match-c"} => @allowed
    }

    full = Map.put(matching, ctx.mention, @allowed)
    fact = publication(ctx.event, full)
    assert {:ok, :mention} = NotificationStore.reconcile(fact)

    assert {:ok, [%{id: id, shape: "single", activity_at: at}]} =
             NotificationStore.page(ctx.owner, 10, "mention")

    assert {:ok, ref} = NotificationRead.reference(ctx.owner, id, &access/1)
    assert {:ok, 1} = NotificationRead.confirm(ctx.owner, ref, &access/1)

    assert {:ok, :notification} =
             NotificationStore.reconcile(change(fact, Map.put(full, ctx.mention, revoked())))

    for {_, key} <- Map.keys(matching) do
      assert {:ok, :withdrawn} =
               NotificationStore.withdraw_subscription(
                 %{fact | proof: :subscription_withdrawn},
                 key
               )
    end

    assert {:ok, :notification} = NotificationStore.reconcile(fact)

    assert {:ok, [%{id: ^id, activity_at: ^at, unread: false}]} =
             NotificationStore.page(ctx.owner, 10)

    assert {:ok, 0} = NotificationRead.confirm(ctx.owner, ref, &access/1)
    assert {:ok, %{notification: 0, mention: 0}} = NotificationRead.summary(ctx.owner)
    assert {:ok, :withdrawn} = NotificationStore.withdraw(%{fact | proof: :withdrawn})
    assert {:ok, []} = NotificationStore.page(ctx.owner, 10)
    assert {:ok, :withdrawn} = NotificationStore.reconcile(fact)
  end

  test "邮件独立资格无站内确认，关闭后重开不能补旧资格，合法迟到 B 恢复原行", ctx do
    full = %{ctx.mention => @allowed, @subscription => @email}
    fact = publication(ctx.event, full)
    assert {:ok, :mention} = NotificationStore.reconcile(fact)
    assert {:ok, [%{id: id}]} = NotificationStore.page(ctx.owner, 10, "mention")
    assert {:ok, ref} = NotificationRead.reference(ctx.owner, id, &access/1)
    assert {:ok, 1} = NotificationRead.confirm(ctx.owner, ref, &access/1)

    assert {:ok, :withdrawn} =
             NotificationStore.reconcile(change(fact, Map.put(full, ctx.mention, revoked())))

    assert {:ok, []} = NotificationStore.page(ctx.owner, 10)

    assert {:ok, :withdrawn} =
             NotificationStore.reconcile(change(fact, Map.put(full, @subscription, @allowed)))

    assert {:ok, []} = NotificationStore.page(ctx.owner, 10)
    late = Map.put(full, {:subscription, "match-b"}, @allowed)
    assert {:ok, :notification} = NotificationStore.reconcile(change(fact, late))
    assert {:ok, [%{id: ^id, unread: false}]} = NotificationStore.page(ctx.owner, 10)
    assert {:ok, :hidden} = NotificationStore.visibility(%{fact | proof: :hidden})
    assert {:error, :unavailable} = NotificationRead.confirm(ctx.owner, ref, &access/1)
    assert {:ok, :visible} = NotificationStore.visibility(%{fact | proof: :visible})
    assert {:ok, 0} = NotificationRead.confirm(ctx.owner, ref, &access/1)
    assert {:ok, %{notification: 0, mention: 0}} = NotificationRead.summary(ctx.owner)

    assert [{nil, 7, nil}] =
             Repo.all(
               from(r in "notice_reasons",
                 join: n in "notice_facts",
                 on: n.id == r.notice_id,
                 where: n.recipient_id == ^ctx.owner and r.instance_ref == "match-a",
                 select: {r.inbox_generation, r.email_generation, r.confirmed_at}
               ),
               prefix: @prefix
             )
  end

  test "先撤 Match 后旧任务迟到，另一范围与另一次编辑独立", ctx do
    fact = publication(ctx.event, %{@subscription => @allowed})

    assert {:ok, :withdrawn} =
             NotificationStore.withdraw_subscription(
               %{fact | proof: :subscription_withdrawn},
               "match-a"
             )

    assert {:ok, :withdrawn} = NotificationStore.reconcile(fact)
    assert {:ok, []} = NotificationStore.page(ctx.owner, 10)
    assert {:ok, :notification} = NotificationStore.reconcile(%{fact | scope: {:binding, 18}})

    edit = %{fact | source: {:edit, Ecto.UUID.generate(), %{@subscription => @allowed}}}
    assert {:ok, :notification} = NotificationStore.reconcile(edit)
    assert {:ok, :withdrawn} = NotificationStore.withdraw(%{edit | proof: :withdrawn})
    assert {:ok, :withdrawn} = NotificationStore.reconcile(edit)

    assert {:ok, :notification} =
             NotificationStore.reconcile(publication(ctx.event, %{@subscription => @allowed}))

    assert {:ok, %{notification: 2}} = NotificationRead.summary(ctx.owner)
    assert {:error, :invalid_fact} = NotificationStore.reconcile(%{fact | scope: {:binding, 0}})
  end

  test "未知 P1 身份拒绝，已证发生等待补查，不能用其他发生解锁", ctx do
    fact = publication(ctx.event, %{ctx.mention => @allowed})
    {:publication, id, _} = fact.source
    now = DateTime.utc_now()

    wait = %{
      recipient_id: ctx.owner,
      scope: fact.scope,
      occurrence: {:publication, id},
      target_ref: fact.target_ref,
      occurred_at: fact.occurred_at,
      generation: 3,
      state: :pending,
      due_at: now,
      expires_at: DateTime.add(now, 600)
    }

    assert {:error, :invalid_wait} = NotificationWait.defer(%{wait | occurrence: :unknown})
    assert {:ok, ticket} = NotificationWait.defer(wait)
    assert {:error, :recovery_required} = NotificationStore.reconcile(fact)
    assert {:ok, []} = NotificationStore.page(ctx.owner, 10, "mention")

    assert {:ok, :pending} =
             NotificationWait.recover(ctx.owner, ticket, fn _ -> {:ok, :pending} end)

    assert {:error, :identity_conflict} =
             NotificationWait.recover(ctx.owner, ticket, fn _ ->
               {:ok, %{generation: 3, event: publication(ctx.event, %{ctx.mention => @allowed})}}
             end)

    assert {:ok, :mention} =
             NotificationWait.recover(ctx.owner, ticket, fn _ ->
               {:ok, %{generation: 3, event: fact}}
             end)

    assert {:ok, %{mention: 1}} = NotificationRead.summary(ctx.owner)
  end

  test "未知订阅欠证时原 Mention 撤下，补查后恢复同一已读展示", ctx do
    fact = publication(ctx.event, %{ctx.mention => @allowed})
    {:publication, id, _} = fact.source
    assert {:ok, :mention} = NotificationStore.reconcile(fact)
    assert {:ok, [%{id: message}]} = NotificationStore.page(ctx.owner, 10, "mention")
    assert {:ok, ref} = NotificationRead.reference(ctx.owner, message, &access/1)
    assert {:ok, 1} = NotificationRead.confirm(ctx.owner, ref, &access/1)

    assert {:ok, :withdrawn} =
             NotificationStore.reconcile(change(fact, %{ctx.mention => revoked()}))

    now = DateTime.utc_now()

    wait = %{
      recipient_id: ctx.owner,
      scope: fact.scope,
      occurrence: {:publication, id},
      target_ref: fact.target_ref,
      occurred_at: fact.occurred_at,
      generation: 3,
      state: :pending,
      due_at: now,
      expires_at: DateTime.add(now, 600)
    }

    assert {:ok, ticket} = NotificationWait.defer(wait)
    assert is_integer(ticket)

    assert {:ok, :pending} =
             NotificationWait.recover(ctx.owner, ticket, fn _ -> {:ok, :pending} end)

    assert {:ok, []} = NotificationStore.page(ctx.owner, 10)
    assert {:ok, []} = NotificationStore.page(ctx.owner, 10, "mention")
    full = change(fact, %{ctx.mention => revoked(), @subscription => @allowed})

    assert {:ok, :notification} =
             NotificationWait.recover(ctx.owner, ticket, fn _ ->
               {:ok, %{generation: 3, event: full}}
             end)

    assert {:ok, [%{id: ^message, unread: false}]} = NotificationStore.page(ctx.owner, 10)
    assert {:ok, 0} = NotificationRead.confirm(ctx.owner, ref, &access/1)
  end

  test "订阅先到时已知直接角色优先，撤销提及不补组，原未读只移动一次", ctx do
    group = %{ctx.event | source: {:comment, 7, :reply, 9, %{{:reply, "r7"} => @allowed}}}
    assert {:ok, [:created]} = NotificationStore.create_batch([group])
    assert {:ok, [%{id: group_id}]} = NotificationStore.page(ctx.owner, 10)
    full = %{{:reply, "r8"} => @allowed, ctx.mention => @allowed, @subscription => @allowed}
    event = %{ctx.event | source: {:comment, 8, :reply, 9, full}}
    assert {:ok, :mention} = NotificationStore.reconcile(event)
    assert {:ok, [%{id: id}]} = NotificationStore.page(ctx.owner, 10, "mention")
    assert {:ok, %{notification: 1, mention: 1}} = NotificationRead.summary(ctx.owner)
    removed = %{event | source: {:comment, 8, :reply, 9, Map.put(full, ctx.mention, revoked())}}
    assert {:ok, :notification} = NotificationStore.reconcile(removed)
    assert {:ok, :notification} = NotificationStore.reconcile(event)
    assert {:ok, rows} = NotificationStore.page(ctx.owner, 10)
    assert Enum.sort(Enum.map(rows, & &1.id)) == Enum.sort([group_id, id])
    assert {:ok, %{notification: 2, mention: 0}} = NotificationRead.summary(ctx.owner)
    assert {:ok, :hidden} = NotificationStore.visibility(%{event | proof: :hidden})
    assert {:ok, %{notification: 1, mention: 0}} = NotificationRead.summary(ctx.owner)
    assert {:ok, :visible} = NotificationStore.visibility(%{event | proof: :visible})
    assert {:ok, %{notification: 2, mention: 0}} = NotificationRead.summary(ctx.owner)
  end

  test "关开偏好不能补旧站内或邮件资格，独立新发生可单独确认", ctx do
    closed = %{@subscription => %{@allowed | inbox: {3, 4}, email: {7, 8}}}
    fact = publication(ctx.event, closed)
    assert {:ok, :withdrawn} = NotificationStore.reconcile(fact)

    assert {:ok, :withdrawn} =
             NotificationStore.reconcile(change(fact, %{@subscription => @allowed}))

    assert {:ok, []} = NotificationStore.page(ctx.owner, 10)
    assert {:error, :invalid_fact} = NotificationStore.reconcile(%{fact | target_ref: :unknown})

    assert {:error, :invalid_fact} =
             NotificationStore.reconcile(%{fact | scope: {:community, 17}})

    assert {:ok, :notification} =
             NotificationStore.reconcile(publication(ctx.event, %{@subscription => @allowed}))

    assert {:ok, %{notification: 1}} = NotificationRead.summary(ctx.owner)
  end

  test "高优先级缺证不临时入组，较低未核准依据不阻塞直接资格", ctx do
    reply = {:reply, "r1"}
    unknown = %{@allowed | authorized: :unknown}

    blocked = %{
      ctx.event
      | source: {:comment, 1, :reply, 9, %{reply => @allowed, ctx.mention => unknown}}
    }

    assert {:error, :unresolved} = NotificationStore.reconcile(blocked)
    assert {:ok, []} = NotificationStore.page(ctx.owner, 10)
    assert {:ok, %{mention: 0, notification: 0}} = NotificationRead.summary(ctx.owner)

    ready = %{
      blocked
      | source:
          {:comment, 1, :reply, 9,
           %{reply => @allowed, ctx.mention => @closed, @subscription => unknown}}
    }

    assert {:ok, :notification} = NotificationStore.reconcile(ready)
    assert {:ok, [%{id: id, shape: "group"}]} = NotificationStore.page(ctx.owner, 10)
    assert {:ok, ref} = NotificationRead.reference(ctx.owner, id, &access/1)
    assert {:ok, 1} = NotificationRead.confirm(ctx.owner, ref, &access/1)

    full = %{
      ready
      | source:
          {:comment, 1, :reply, 9,
           %{reply => @allowed, ctx.mention => @closed, @subscription => @allowed}}
    }

    assert {:ok, :notification} = NotificationStore.reconcile(full)
    assert {:ok, [%{id: ^id, unread: false}]} = NotificationStore.page(ctx.owner, 10)
    assert {:ok, %{notification: 0}} = NotificationRead.summary(ctx.owner)
  end

  test "已读退订历史不能覆盖当前拒绝或未知授权", ctx do
    fact = publication(ctx.event, %{@subscription => @allowed})
    assert {:ok, :notification} = NotificationStore.reconcile(fact)
    assert {:ok, [%{id: id}]} = NotificationStore.page(ctx.owner, 10)
    assert {:ok, ref} = NotificationRead.reference(ctx.owner, id, &access/1)
    assert {:ok, 1} = NotificationRead.confirm(ctx.owner, ref, &access/1)

    assert {:ok, :withdrawn} =
             NotificationStore.withdraw_subscription(
               %{fact | proof: :subscription_withdrawn},
               "match-a"
             )

    assert {:ok, :hidden} = NotificationStore.visibility(%{fact | proof: :hidden})

    for eligibility <- [false, :unknown] do
      denied = change(fact, %{@subscription => %{@allowed | authorized: eligibility}})
      assert NotificationStore.reconcile(denied) in [{:ok, :withdrawn}, {:error, :unresolved}]
      assert {:ok, []} = NotificationStore.page(ctx.owner, 10)
      assert {:error, :unavailable} = NotificationRead.confirm(ctx.owner, ref, &access/1)
    end

    assert {:ok, :notification} = NotificationStore.reconcile(fact)
    assert {:ok, [%{id: ^id, unread: false}]} = NotificationStore.page(ctx.owner, 10)
    assert {:ok, %{notification: 0}} = NotificationRead.summary(ctx.owner)
  end

  defp channel(mask, bit), do: if(Bitwise.band(mask, bit) == 0, do: @closed, else: @allowed)
  defp revoked, do: %{@allowed | revoked: true}
  defp access(ids), do: {:ok, 1, MapSet.new(ids)}

  defp publication(event, evidence) do
    %{event | source: {:publication, Ecto.UUID.generate(), evidence}}
  end

  defp change(%{source: {:publication, id, _}} = event, evidence) do
    %{event | source: {:publication, id, evidence}}
  end

  defp members(owner, occurrence) do
    Repo.all(
      from(n in "notice_facts",
        join: m in "message_members",
        on: m.notice_id == n.id,
        join: row in "messages",
        on: row.id == m.message_id,
        where:
          n.recipient_id == ^owner and n.occurrence_ref == ^occurrence and m.active and m.visible,
        select: %{id: row.id, stream: row.stream, shape: row.shape, unread: row.unread}
      ),
      prefix: @prefix
    )
  end
end
