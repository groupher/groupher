defmodule GroupherServer.Test.Messaging.MessageConcurrencyTest do
  @moduledoc "MSG1.3 双连接和终局凭据对照。独立测试事务只使用本用例创建的账户。"

  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.Accounts
  alias Accounts.Model.User

  @prefix "messaging"
  @now ~U[2026-12-26 00:00:00.000000Z]
  @tables ~w(read_receipts notice_deliveries notice_waits unread_summaries message_members messages notice_reasons notice_facts)
  @moduletag timeout: 60_000

  setup do
    {owner, actor, peer} =
      Sandbox.unboxed_run(Repo, fn ->
        user = fixture_user()
        actor = fixture_user()
        peer = fixture_user()
        {%{recipient_id: user.id, scope_type: "binding", scope_ref: 101}, actor.id, peer.id}
      end)

    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        Repo.transaction(fn ->
          facts =
            from(n in "notice_facts", where: n.recipient_id == ^owner.recipient_id, select: n.id)

          for table <- @tables do
            query =
              if table in ~w(notice_deliveries notice_reasons) do
                from(row in table, where: row.notice_id in subquery(facts))
              else
                from(row in table, where: row.recipient_id == ^owner.recipient_id)
              end

            Repo.delete_all(query, prefix: @prefix)
          end
        end)
      end)
    end)

    {:ok, owner: owner, actor: actor, peer: peer}
  end

  test "同一发生并发首写与重放只认领一份展示，独立理由各保留一次", %{owner: owner} do
    occurrence = Ecto.UUID.generate()
    first = Ecto.UUID.generate()
    second = Ecto.UUID.generate()
    calls = [first, first, second]
    results = race(calls, fn instance -> single(owner, occurrence, instance) end)
    assert Enum.uniq(results) |> length() == 1

    inspect_store(fn ->
      assert count("notice_facts", owner) == 1
      assert count("messages", owner) == 1
      assert count("message_members", owner) == 1
      assert count("notice_reasons", owner) == 2
      assert unread(owner, "mention") == 1
      assert single(owner, occurrence, second) == hd(results)
      assert unread(owner, "mention") == 1
    end)
  end

  test "同组并发首写按代次串行，异组并发只增加各自的摘要贡献", %{owner: owner, actor: actor} do
    race([{1, 7}, {2, 7}, {3, 8}, {4, 9}], fn {occurrence, target} ->
      append(owner, actor, occurrence, target)
    end)

    inspect_store(fn ->
      assert count("messages", owner) == 3
      assert count("message_members", owner) == 4
      assert unread(owner, "notification") == 3

      assert Repo.all(
               from(m in "messages",
                 where: m.recipient_id == ^owner.recipient_id,
                 order_by: m.target_ref,
                 select: {m.target_ref, m.latest_generation}
               ),
               prefix: @prefix
             ) == [{"7", 2}, {"8", 1}, {"9", 1}]

      assert Repo.all(
               from(m in "message_members",
                 where: m.recipient_id == ^owner.recipient_id,
                 order_by: m.generation,
                 select: m.generation
               ),
               prefix: @prefix
             ) == [1, 1, 1, 2]

      append(owner, actor, 2, 7)
      assert count("message_members", owner) == 4
      assert unread(owner, "notification") == 3
    end)
  end

  test "先撤后建及并发撤销只能终止原事实，迁回原社区不复用范围", %{owner: owner} do
    occurrence = Ecto.UUID.generate()
    instance = Ecto.UUID.generate()
    old = owner
    moved = %{owner | scope_ref: 102}
    returned = %{owner | scope_ref: 103}

    inspect_store(fn ->
      withdraw(old, occurrence)
      assert single(old, occurrence, instance) == :withdrawn
      single(moved, occurrence, instance)
      single(returned, occurrence, instance)
      assert unread(owner, "mention") == 2
    end)

    race([:revoke, :replay], fn
      :revoke -> withdraw(moved, occurrence)
      :replay -> single(moved, occurrence, instance)
    end)

    inspect_store(fn ->
      withdraw(old, occurrence)
      withdraw(moved, occurrence)
      assert count("notice_facts", owner) == 3
      assert count("messages", owner) == 2
      assert unread(owner, "mention") == 1

      assert Repo.all(
               from(m in "message_members",
                 where: m.recipient_id == ^owner.recipient_id and m.active,
                 select: m.scope_ref
               ),
               prefix: @prefix
             ) == [103]
    end)
  end

  test "撤权与标读交错只扣一次，恢复不借新授权首次交付", %{owner: owner} do
    occurrence = Ecto.UUID.generate()
    instance = Ecto.UUID.generate()
    id = inspect_store(fn -> single(owner, occurrence, instance) end)

    race([:hide, :read], fn operation ->
      coordinate(owner, fn ->
        row = lock_message(id)

        case operation do
          :hide ->
            change_visibility(row, false)

          :read ->
            if row.visible do
              update_row("messages", id, read_at: @now, unread: false)
              if row.unread, do: add_summary(owner, "mention", -1)
            end
        end
      end)
    end)

    inspect_store(fn ->
      assert unread(owner, "mention") == 0
      row = lock_message(id)
      refute row.visible
      change_visibility(row, true)
      assert unread(owner, "mention") == if(is_nil(row.read_at), do: 1, else: 0)
      assert count("messages", owner) == 1
      assert count("message_members", owner) == 1
    end)
  end

  test "去敏与重复回放保留原终局、其他参与者及摘要", %{owner: owner, actor: actor, peer: peer} do
    inspect_store(fn ->
      append(owner, actor, 1, 7)
      append(owner, peer, 2, 7)

      for _ <- 1..2 do
        coordinate(owner, fn ->
          rows =
            from(m in "message_members",
              where: m.recipient_id == ^owner.recipient_id and m.actor_id == ^actor,
              select: m.notice_id
            )

          ids = Repo.all(rows, prefix: @prefix)

          for id <- ids do
            update_row("notice_facts", id, withdrawn_at: @now)
            revoke_reasons(id)
          end

          Repo.update_all(
            rows,
            [set: [actor_id: nil, active: false, visible: false, withdrawn_at: @now]],
            prefix: @prefix
          )
        end)
      end

      assert count("message_members", owner) == 2
      assert count("notice_facts", owner) == 2
      assert unread(owner, "notification") == 1

      assert Repo.all(
               from(m in "message_members",
                 where: m.recipient_id == ^owner.recipient_id,
                 order_by: m.generation,
                 select: {m.actor_id, m.active}
               ),
               prefix: @prefix
             ) ==
               [{nil, false}, {peer, true}]

      assert append(owner, actor, 1, 7) == :withdrawn
    end)
  end

  test "组内撤销只余订阅，转 Single 继承原成员阅读，不连带另一成员", %{owner: owner, actor: actor} do
    inspect_store(fn ->
      for read? <- [true, false] do
        scope = %{owner | scope_ref: if(read?, do: 301, else: 302)}
        append(scope, actor, 1, 7)
        append(scope, actor, 2, 7)

        group =
          Repo.one!(
            from(m in "messages",
              where:
                m.scope_ref == ^scope.scope_ref and
                  m.recipient_id == ^scope.recipient_id,
              select: m.id
            ),
            prefix: @prefix
          )

        if read?, do: update_row("messages", group, read_through: 1)

        coordinate(scope, fn ->
          fact = claim(scope, "1", "comment")
          reason(fact.id, Ecto.UUID.generate(), "subscription")
          message = lock_message(group)
          original = from(m in "message_members", where: m.notice_id == ^fact.id and m.active)
          generation = Repo.one!(from(m in original, select: m.generation), prefix: @prefix)
          read = generation <= message.read_through

          revoke =
            from(r in "notice_reasons", where: r.notice_id == ^fact.id and r.type == "reply")

          Repo.update_all(revoke, [set: [revoked_at: @now]], prefix: @prefix)
          Repo.update_all(original, [set: [active: false, visible: false]], prefix: @prefix)

          next =
            insert(
              "messages",
              Map.merge(scope, %{
                shape: "single",
                stream: "notification",
                single_notice_id: fact.id,
                visible: true,
                unread: not read,
                activity_at: @now,
                read_at: if(read, do: @now)
              })
            )

          insert(
            "message_members",
            Map.merge(scope, %{
              message_id: next,
              notice_id: fact.id,
              single_notice_id: fact.id,
              shape: "single",
              occurred_at: @now
            })
          )

          if not read, do: add_summary(scope, "notification", 1)

          assert Repo.one!(
                   from(m in "messages",
                     where: m.id == ^next,
                     select: {m.unread, m.read_at}
                   ),
                   prefix: @prefix
                 ) == {not read, if(read, do: @now)}

          assert Repo.one!(
                   from(m in "message_members",
                     where: m.message_id == ^group and m.active,
                     select: m.generation
                   ),
                   prefix: @prefix
                 ) == 2

          assert Repo.one!(
                   from(m in "message_members",
                     where: m.notice_id == ^fact.id and m.active,
                     select: m.message_id
                   ),
                   prefix: @prefix
                 ) == next
        end)
      end

      assert unread(owner, "notification") == 3
    end)
  end

  test "已读 Mention 回落与迟到补理由沿用同一行，整体撤销永久终止", %{owner: owner} do
    inspect_store(fn ->
      occurrence = Ecto.UUID.generate()
      instance = Ecto.UUID.generate()
      id = single(owner, occurrence, instance)

      coordinate(owner, fn ->
        fact = claim(owner, occurrence, "publication")
        reason(fact.id, Ecto.UUID.generate(), "subscription")
        update_row("messages", id, read_at: @now, unread: false)
        add_summary(owner, "mention", -1)

        mention =
          from(r in "notice_reasons", where: r.notice_id == ^fact.id and r.type == "mention")

        Repo.update_all(mention, [set: [revoked_at: @now]], prefix: @prefix)
        update_row("messages", id, stream: "notification")
      end)

      assert single(owner, occurrence, instance) == id

      assert Repo.one!(
               from(m in "messages",
                 where: m.id == ^id,
                 select: {m.stream, m.unread, m.read_at}
               ),
               prefix: @prefix
             ) == {"notification", false, @now}

      assert unread(owner, "mention") == 0
      assert count("message_members", owner) == 1
      withdraw(owner, occurrence)
      assert single(owner, occurrence, Ecto.UUID.generate()) == :withdrawn
      assert count("messages", owner) == 1
    end)
  end

  test "原授权代次失效时等待终止，恢复和等待反序只允许一次首次交付", %{owner: owner} do
    inspect_store(fn ->
      first = Ecto.UUID.generate()
      second = Ecto.UUID.generate()
      r1 = Ecto.UUID.generate()
      r2 = Ecto.UUID.generate()
      assert wait(owner, first, r1, 1, 2) == :expired
      assert wait(owner, first, r1, 1, 1) == :withdrawn
      assert count("messages", owner) == 0
      assert wait(owner, second, r2, 1, nil) == :suspended
      assert count("notice_waits", owner) == 1
      assert wait(owner, second, r2, 1, 1) == :ready
      assert wait(owner, second, r2, 1, 1) == :ready
      assert count("notice_waits", owner) == 0
      assert count("messages", owner) == 1
      assert unread(owner, "mention") == 1
    end)
  end

  defp fixture_user do
    login = "msg_" <> String.slice(Ecto.UUID.generate(), 0, 8)
    {:ok, user} = db_insert(:user, %{login: login})
    user
  end

  defp wait(owner, occurrence, instance, original, current) do
    coordinate(owner, fn ->
      fact = claim(owner, occurrence, "publication")
      pending = from(w in "notice_waits", where: w.notice_id == ^fact.id)

      cond do
        fact.withdrawn_at != nil ->
          :withdrawn

        current == nil ->
          attrs =
            Map.merge(owner, %{
              notice_id: fact.id,
              target_type: "article",
              target_ref: occurrence,
              channel: "inbox",
              state: "suspended"
            })

          insert("notice_waits", attrs, on_conflict: :nothing)
          :suspended

        current != original ->
          update_row("notice_facts", fact.id, withdrawn_at: @now)
          Repo.delete_all(pending, prefix: @prefix)
          :expired

        true ->
          Repo.delete_all(pending, prefix: @prefix)
          single(owner, occurrence, instance)
          :ready
      end
    end)
  end

  defp single(owner, occurrence, instance) do
    coordinate(owner, fn ->
      fact = claim(owner, occurrence, "publication")

      if fact.withdrawn_at do
        :withdrawn
      else
        reason(fact.id, instance, "mention")
        existing = from(m in "messages", where: m.single_notice_id == ^fact.id, select: m.id)

        case Repo.one(existing, prefix: @prefix) do
          nil ->
            message =
              insert(
                "messages",
                Map.merge(owner, %{
                  shape: "single",
                  stream: "mention",
                  single_notice_id: fact.id,
                  activity_at: @now,
                  visible: true,
                  unread: true
                })
              )

            insert(
              "message_members",
              Map.merge(owner, %{
                notice_id: fact.id,
                message_id: message,
                single_notice_id: fact.id,
                shape: "single",
                occurred_at: @now
              })
            )

            add_summary(owner, "mention", 1)
            message

          message ->
            message
        end
      end
    end)
  end

  defp append(owner, actor, occurrence, target) do
    coordinate(owner, fn ->
      instance = Integer.to_string(occurrence)
      fact = claim(owner, instance, "comment")

      cond do
        fact.withdrawn_at != nil ->
          :withdrawn

        Repo.exists?(from(m in "message_members", where: m.notice_id == ^fact.id),
          prefix: @prefix
        ) ->
          :replayed

        true ->
          reason(fact.id, instance, "reply")

          attrs =
            Map.merge(owner, %{
              shape: "group",
              stream: "notification",
              group_type: "reply",
              target_type: "comment",
              target_ref: Integer.to_string(target),
              latest_generation: 0,
              read_through: 0
            })

          insert("messages", attrs, on_conflict: :nothing)

          row =
            Repo.one!(
              from(m in "messages",
                where:
                  m.recipient_id == ^owner.recipient_id and m.scope_ref == ^owner.scope_ref and
                    m.scope_type == ^owner.scope_type and m.group_type == "reply" and
                    m.target_type == "comment" and m.target_ref == ^attrs.target_ref and
                    is_nil(m.closed_at),
                lock: "FOR UPDATE",
                select: %{id: m.id, unread: m.unread, generation: m.latest_generation}
              ),
              prefix: @prefix
            )

          generation = row.generation + 1

          insert(
            "message_members",
            Map.merge(owner, %{
              notice_id: fact.id,
              message_id: row.id,
              shape: "group",
              actor_id: actor,
              generation: generation,
              occurred_at: @now
            })
          )

          update_row("messages", row.id,
            visible: true,
            unread: true,
            activity_at: @now,
            latest_generation: generation
          )

          if not row.unread, do: add_summary(owner, "notification", 1)
          generation
      end
    end)
  end

  defp withdraw(owner, occurrence) do
    coordinate(owner, fn ->
      fact = claim(owner, occurrence, "publication")
      update_row("notice_facts", fact.id, withdrawn_at: @now)
      revoke_reasons(fact.id)

      rows =
        from(m in "message_members",
          where: m.notice_id == ^fact.id and m.active,
          select: m.message_id
        )

      for id <- Repo.all(rows, prefix: @prefix) do
        change_visibility(lock_message(id), false)

        Repo.update_all(rows, [set: [active: false, visible: false, withdrawn_at: @now]],
          prefix: @prefix
        )
      end
    end)
  end

  defp revoke_reasons(id) do
    rows = from(r in "notice_reasons", where: r.notice_id == ^id and is_nil(r.revoked_at))
    Repo.update_all(rows, [set: [revoked_at: @now]], prefix: @prefix)
  end

  defp change_visibility(row, visible) do
    unread = visible and is_nil(row.read_at)
    update_row("messages", row.id, visible: visible, unread: unread)
    members = from(m in "message_members", where: m.message_id == ^row.id and m.active)
    Repo.update_all(members, [set: [visible: visible]], prefix: @prefix)
    delta = if(unread, do: 1, else: 0) - if(row.unread, do: 1, else: 0)
    if delta != 0, do: add_summary(%{recipient_id: row.recipient_id}, row.stream, delta)
  end

  defp lock_message(id) do
    Repo.one!(
      from(m in "messages",
        where: m.id == ^id,
        lock: "FOR UPDATE",
        select: %{
          id: m.id,
          recipient_id: m.recipient_id,
          stream: m.stream,
          visible: m.visible,
          unread: m.unread,
          read_through: m.read_through,
          read_at: m.read_at
        }
      ),
      prefix: @prefix
    )
  end

  defp claim(owner, occurrence, type) do
    attrs =
      Map.merge(owner, %{occurrence_type: type, occurrence_ref: occurrence, occurred_at: @now})

    insert("notice_facts", attrs, on_conflict: :nothing)

    Repo.one!(
      from(n in "notice_facts",
        where:
          n.recipient_id == ^owner.recipient_id and n.scope_type == ^owner.scope_type and
            n.scope_ref == ^owner.scope_ref and n.occurrence_type == ^type and
            n.occurrence_ref == ^occurrence,
        lock: "FOR UPDATE",
        select: %{id: n.id, withdrawn_at: n.withdrawn_at}
      ),
      prefix: @prefix
    )
  end

  defp reason(notice, instance, type) do
    insert(
      "notice_reasons",
      %{
        notice_id: notice,
        instance_ref: instance,
        type: type,
        source_revision: 1,
        role_state: "proven",
        authorization_state: "allowed",
        inbox_generation: 1,
        confirmed_at: @now
      },
      on_conflict: :nothing
    )
  end

  defp add_summary(owner, stream, delta) do
    rows =
      from(s in "unread_summaries",
        where: s.recipient_id == ^owner.recipient_id and s.stream == ^stream
      )

    insert("unread_summaries", %{recipient_id: owner.recipient_id, stream: stream},
      on_conflict: :nothing
    )

    assert {1, nil} = Repo.update_all(rows, [inc: [visible_unread_count: delta]], prefix: @prefix)
  end

  defp unread(owner, stream) do
    Repo.one!(
      from(s in "unread_summaries",
        where: s.recipient_id == ^owner.recipient_id and s.stream == ^stream,
        select: s.visible_unread_count
      ),
      prefix: @prefix
    )
  end

  defp count("notice_reasons", owner) do
    query =
      from(r in "notice_reasons",
        join: n in "notice_facts",
        on: n.id == r.notice_id,
        where: n.recipient_id == ^owner.recipient_id
      )

    Repo.aggregate(query, :count, prefix: @prefix)
  end

  defp count(table, owner) do
    Repo.aggregate(from(row in table, where: row.recipient_id == ^owner.recipient_id), :count,
      prefix: @prefix
    )
  end

  defp insert(table, attrs, opts \\ []) do
    row = Map.merge(attrs, %{inserted_at: @now, updated_at: @now})

    if opts == [] do
      {1, [%{id: id}]} = Repo.insert_all(table, [row], prefix: @prefix, returning: [:id])
      id
    else
      Repo.insert_all(table, [row], Keyword.put(opts, :prefix, @prefix))
    end
  end

  defp update_row(table, id, fields) do
    assert {1, nil} =
             Repo.update_all(from(row in table, where: row.id == ^id), [set: fields],
               prefix: @prefix
             )
  end

  defp coordinate(owner, fun) do
    {:ok, value} =
      Repo.transaction(fn ->
        Repo.one!(
          from(u in User, where: u.id == ^owner.recipient_id, select: u.id, lock: "FOR SHARE")
        )

        fun.()
      end)

    value
  end

  defp inspect_store(fun), do: Sandbox.unboxed_run(Repo, fun)

  defp race(items, fun) do
    parent = self()

    tasks =
      for item <- items do
        Task.async(fn ->
          Sandbox.unboxed_run(Repo, fn ->
            send(parent, {:ready, self()})

            receive do
              :go -> fun.(item)
            after
              5_000 -> raise "fixture barrier expired"
            end
          end)
        end)
      end

    for task <- tasks do
      assert_receive {:ready, pid} when pid == task.pid, 5_000
    end

    Enum.each(tasks, &send(&1.pid, :go))
    Task.await_many(tasks, 15_000)
  end
end
