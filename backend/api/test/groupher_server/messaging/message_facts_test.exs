defmodule GroupherServer.Test.Messaging.MessageFactsTest do
  @moduledoc "MSG1.2 隔离存储约束和读快照反例，不接入现役写入或投递。"
  use GroupherServer.TestMate, async: false

  import Ecto.Query

  alias GroupherServer.Accounts
  alias Accounts.Model.{User, UserFollower}

  @prefix "messaging"
  @now ~U[2026-12-26 00:00:00Z]

  setup do
    {:ok, user} = db_insert(:user)
    {:ok, other} = db_insert(:user)
    owner = %{recipient_id: user.id, scope_type: "binding", scope_ref: 7}
    {:ok, owner: owner, other: other.id}
  end

  test "空范围、共享、绑定和同父级多目标各自唯一，未知及无效身份拒绝", %{owner: owner, other: other} do
    none = %{owner | scope_type: "none", scope_ref: 0}
    shared = %{none | scope_type: "shared"}
    id = fact(none, "pa")
    refute id == fact(shared, "pa")
    refute id == fact(owner, "pa")
    refute id == fact(none, "pb")
    refute id == fact(%{none | recipient_id: other}, "pa")
    refute id == fact(none, Ecto.UUID.generate(), "edit")
    reject(:unique_violation, fn -> fact(none, "pa") end)
    reject(:check_violation, fn -> fact(%{none | scope_ref: 7}, "pa") end)
    reject(:check_violation, fn -> fact(%{owner | scope_ref: 0}, "pa") end)
    reject(:check_violation, fn -> fact(owner, "unknown") end)
    reject(:check_violation, fn -> fact(owner, "pa", "unknown") end)
    reject(:not_null_violation, fn -> fact(%{owner | scope_type: nil}, "pa") end)
    reject(:not_null_violation, fn -> fact(owner, nil) end)
    reject(:foreign_key_violation, fn -> fact(%{owner | recipient_id: -1}, "pa") end)
  end

  test "原 Binding 内 P1 与提及同一发生，编辑和连续实例分别编码", %{owner: owner} do
    publication = Ecto.UUID.generate()
    edit = Ecto.UUID.generate()
    r1 = Ecto.UUID.generate()
    r2 = Ecto.UUID.generate()
    notice = fact(owner, publication, "publication")
    insert("notice_reasons", reason(notice, r1))
    insert("notice_reasons", %{reason(notice, Ecto.UUID.generate()) | type: "subscription"})
    reject(:unique_violation, fn -> fact(owner, publication, "publication") end)
    refute fact(%{owner | scope_type: "community"}, publication, "publication") == notice
    refute fact(%{owner | scope_ref: 8}, publication, "publication") == notice
    edited = fact(owner, edit, "edit")
    refute edited == notice
    insert("notice_reasons", reason(edited, r2))

    for invalid <- ["A0000000-0000-0000-0000-000000000000", "p1", "1/4"] do
      reject(:check_violation, fn -> fact(owner, invalid, "publication") end)
      reject(:check_violation, fn -> fact(owner, invalid, "edit") end)
      reject(:check_violation, fn -> insert("notice_reasons", reason(notice, invalid)) end)
    end

    for invalid <- ["0", "01", "9223372036854775808", "actor/target"] do
      reject(:check_violation, fn -> fact(owner, invalid, "comment") end)
      reject(:check_violation, fn -> fact(owner, invalid, "follow") end)
    end
  end

  test "真实关注重建后迟到撤销只影响旧关系，原组与新成员保持独立", %{
    owner: owner,
    other: other
  } do
    actor = Repo.get!(User, other)
    recipient = Repo.get!(User, owner.recipient_id)
    owner = %{owner | scope_type: "none", scope_ref: 0}
    assert {:ok, _} = Accounts.Fans.follow(actor, recipient)
    first = Repo.get_by!(UserFollower, user_id: recipient.id, follower_id: actor.id)
    assert {:ok, _} = Accounts.Fans.undo_follow(actor, recipient)
    assert Repo.get(UserFollower, first.id) == nil
    assert {:ok, _} = Accounts.Fans.follow(actor, recipient)
    second = Repo.get_by!(UserFollower, user_id: recipient.id, follower_id: actor.id)
    refute first.id == second.id

    # 消费次序 A、B、U。关系来自真实命令，消息侧仅用隔离存储对照。
    group =
      group(owner, %{
        group_type: "follow",
        target_type: "user",
        target_ref: Integer.to_string(recipient.id),
        latest_generation: 2
      })

    {old, old_reason} = follow_fact(owner, first)
    {new, new_reason} = follow_fact(owner, second)

    old_member =
      place(owner, group, old, 1, %{actor_id: actor.id, occurred_at: first.inserted_at})

    new_member =
      place(owner, group, new, 2, %{actor_id: actor.id, occurred_at: second.inserted_at})

    insert("unread_summaries", %{
      recipient_id: recipient.id,
      stream: "notification",
      visible_unread_count: 1
    })

    revoked_at = DateTime.add(second.inserted_at, 1, :second)

    for expected <- [1, 0] do
      pending = from(n in "notice_facts", where: n.id == ^old and is_nil(n.withdrawn_at))

      assert {^expected, nil} =
               Repo.update_all(pending, [set: [withdrawn_at: revoked_at]], prefix: @prefix)

      if expected == 1 do
        update_row("notice_reasons", old_reason, revoked_at: revoked_at)

        update_row("message_members", old_member,
          active: false,
          visible: false,
          withdrawn_at: revoked_at
        )
      end

      reject(:unique_violation, fn -> fact(owner, Integer.to_string(first.id), "follow") end)

      assert Repo.one!(
               from(m in "message_members",
                 where: m.id == ^new_member,
                 select: {m.active, m.generation}
               ),
               prefix: @prefix
             ) == {true, 2}

      assert Repo.one!(
               from(r in "notice_reasons",
                 where: r.id == ^new_reason,
                 select: r.revoked_at
               ),
               prefix: @prefix
             ) == nil

      assert Repo.one!(
               from(n in "notice_facts",
                 where: n.id == ^new,
                 select: {n.occurrence_ref, n.withdrawn_at}
               ),
               prefix: @prefix
             ) ==
               {Integer.to_string(second.id), nil}
    end

    assert Repo.one!(
             from(s in "unread_summaries",
               where: s.recipient_id == ^recipient.id,
               select: s.visible_unread_count
             ),
             prefix: @prefix
           ) == 1

    assert Repo.get!(UserFollower, second.id).follower_id == actor.id
  end

  test "同次回复只按评论创建认领，角色与提及共用一个发生", %{owner: owner} do
    notice = fact(owner, "123", "comment")
    reject(:check_violation, fn -> fact(owner, "123", "reply") end)

    for type <- ["comment", "reply", "mention"] do
      instance = if type == "mention", do: Ecto.UUID.generate(), else: "123"
      insert("notice_reasons", %{reason(notice, instance) | type: type})
      reject(:unique_violation, fn -> fact(owner, "123", "comment") end)
    end

    message = single(owner, notice)
    place(owner, message, notice, nil)

    assert Repo.aggregate(
             from(r in "notice_reasons", where: r.notice_id == ^notice),
             :count,
             prefix: @prefix
           ) == 3

    assert Repo.aggregate(
             from(m in "message_members", where: m.notice_id == ^notice and m.active),
             :count,
             prefix: @prefix
           ) == 1
  end

  test "规范实例容量覆盖请求、资源修订和 Match，超长拒绝且不截断", %{owner: owner} do
    uuid = Ecto.UUID.generate()
    maximum = "9223372036854775807"
    request = "article_co_author/#{uuid}/#{maximum}/cancelled"
    resource = "#{uuid}/#{maximum}/#{maximum}"
    match = Enum.join([uuid, Ecto.UUID.generate(), Ecto.UUID.generate()], "/")
    assert byte_size(request) == 84
    assert byte_size(resource) == 76
    assert byte_size(match) == 110
    fact(owner, request, "request")
    notice = fact(owner, resource, "resource_change")
    insert("notice_reasons", %{reason(notice, match) | type: "subscription"})

    occurrence = String.duplicate("a", 128)
    instance = String.duplicate("b", 160)
    fact(owner, occurrence)
    insert("notice_reasons", %{reason(notice, instance) | type: "subscription"})
    reject(:check_violation, fn -> fact(owner, occurrence <> "x") end)
    reject(:check_violation, fn -> fact(owner, occurrence <> " ") end)

    reject(:check_violation, fn ->
      insert("notice_reasons", %{reason(notice, instance <> "x") | type: "subscription"})
    end)
  end

  test "Single 与 Notice 的复合外键独立生效，跨人、跨范围、成员错挂均拒绝", %{owner: owner, other: other} do
    a = fact(owner, "pa")
    b = fact(owner, "pb")
    wrong_person = %{owner | recipient_id: other}
    wrong_scope = %{owner | scope_ref: 8}

    for invalid <- [wrong_person, wrong_scope] do
      reject(:foreign_key_violation, fn -> single(invalid, a) end)
    end

    message = single(owner, a)
    reject(:unique_violation, fn -> single(owner, a) end)
    reject(:foreign_key_violation, fn -> place(owner, message, b, nil) end)
    reject(:check_violation, fn -> place(owner, message, a, nil, %{single_notice_id: nil}) end)
    reject(:foreign_key_violation, fn -> place(wrong_scope, message, a, nil) end)
    reject(:foreign_key_violation, fn -> place(wrong_person, message, a, nil) end)
    place(owner, message, a, nil)
    group = group(owner)
    reject(:unique_violation, fn -> place(owner, group, a, 1) end)
    reject(:check_violation, fn -> place(owner, group, b, 0) end)
    reject(:foreign_key_violation, fn -> place(owner, group, b, nil) end)
    place(owner, group, b, 1)
    reject(:unique_violation, fn -> place(owner, group, fact(owner, "pc"), 1) end)
  end

  test "隐藏组占开放位，撤掉原贡献后允许 Single，关闭后才可建新组", %{owner: owner} do
    notice = fact(owner, "123", "comment")
    first = group(owner, %{visible: false, unread: false})
    member = place(owner, first, notice, 1, %{visible: false})
    reject(:unique_violation, fn -> group(owner) end)
    reject(:check_violation, fn -> group(owner, %{target_ref: nil}) end)
    reject(:check_violation, fn -> group(owner, %{latest_generation: nil}) end)
    reject(:check_violation, fn -> group(owner, %{read_through: 2}) end)
    reject(:check_violation, fn -> group(owner, %{stream: "mention"}) end)

    reject(:check_violation, fn ->
      group(owner, %{group_type: "reply", target_type: "article"})
    end)

    message = single(owner, notice)
    reject(:unique_violation, fn -> place(owner, message, notice, nil) end)
    update_row("message_members", member, active: false, visible: false, withdrawn_at: @now)
    place(owner, message, notice, nil)
    update_row("messages", first, closed_at: @now)
    refute group(owner) == first

    assert Repo.aggregate(
             from(m in "message_members", where: m.notice_id == ^notice and m.active),
             :count,
             prefix: @prefix
           ) == 1
  end

  test "独立理由、待查和渠道凭据按发生隔离，撤销后重放不复活", %{owner: owner} do
    a = fact(owner, "pa")
    b = fact(owner, "pb")
    r1 = Ecto.UUID.generate()
    r2 = Ecto.UUID.generate()
    reason = insert("notice_reasons", reason(a, r1))
    insert("notice_reasons", reason(a, r2))
    insert("notice_reasons", reason(b, r1))
    reject(:unique_violation, fn -> insert("notice_reasons", reason(a, r1)) end)
    reject(:check_violation, fn -> insert("notice_reasons", reason(a, "unknown")) end)

    reject(:check_violation, fn ->
      insert("notice_reasons", %{reason(a, Ecto.UUID.generate()) | role_state: "unknown"})
    end)

    wait =
      Map.merge(owner, %{
        notice_id: a,
        channel: "inbox",
        state: "pending",
        due_at: @now,
        target_type: "article",
        target_ref: "abc"
      })

    insert("notice_waits", wait)
    insert("notice_waits", %{wait | channel: "email"})
    insert("notice_waits", Map.put(wait, :reason_id, reason))
    reject(:unique_violation, fn -> insert("notice_waits", wait) end)
    reject(:unique_violation, fn -> insert("notice_waits", Map.put(wait, :reason_id, reason)) end)

    reject(:foreign_key_violation, fn ->
      insert("notice_waits", Map.merge(wait, %{notice_id: b, reason_id: reason}))
    end)

    reject(:check_violation, fn -> insert("notice_waits", %{wait | due_at: nil}) end)

    delivery = %{
      notice_id: a,
      channel: "email",
      delivery_scope: "default",
      state: "accepted",
      accepted_at: @now
    }

    insert("notice_deliveries", delivery)
    reject(:unique_violation, fn -> insert("notice_deliveries", delivery) end)

    reject(:check_violation, fn ->
      insert("notice_deliveries", %{delivery | notice_id: b, accepted_at: nil})
    end)

    update_row("notice_reasons", reason, revoked_at: @now)
    update_row("notice_facts", a, withdrawn_at: @now)
    reject(:unique_violation, fn -> fact(owner, "pa") end)
    reject(:unique_violation, fn -> insert("notice_reasons", reason(a, r1)) end)

    assert Repo.aggregate(
             from(r in "notice_reasons", where: r.notice_id == ^a and is_nil(r.revoked_at)),
             :count,
             prefix: @prefix
           ) == 1
  end

  test "全部已读保留首次结果，后续活动与换流不扩大重放范围", %{owner: owner} do
    ref = Ecto.UUID.generate()
    notice = fact(owner, Ecto.UUID.generate(), "publication")
    id = single(owner, notice)
    place(owner, id, notice, nil)

    insert("unread_summaries", %{
      recipient_id: owner.recipient_id,
      stream: "mention",
      visible_unread_count: 1
    })

    assert confirm_all(owner.recipient_id, ref, "mention") == 1
    next_notice = fact(owner, Ecto.UUID.generate(), "publication")
    next = single(owner, next_notice)
    place(owner, next, next_notice, nil)
    update_row("unread_summaries", owner.recipient_id, visible_unread_count: 1)
    update_row("messages", id, stream: "notification")
    assert confirm_all(owner.recipient_id, ref, "mention") == 1
    assert confirm_all(owner.recipient_id, ref, "notification") == {:error, :conflict}

    assert Repo.one!(from(m in "messages", where: m.id == ^next, select: m.unread),
             prefix: @prefix
           )

    assert Repo.one!(
             from(s in "unread_summaries",
               where: s.recipient_id == ^owner.recipient_id,
               select: s.visible_unread_count
             ),
             prefix: @prefix
           ) == 1

    assert confirm_all(owner.recipient_id, Ecto.UUID.generate(), "mention") == 1
    assert confirm_all(owner.recipient_id, Ecto.UUID.generate(), "mention") == 0
  end

  test "组内确认仅推进至最后可见代次，重放不会覆盖隐藏尾部和新增活动", %{owner: owner} do
    ref = Ecto.UUID.generate()
    message = group(owner, %{latest_generation: 4})

    members =
      for generation <- 1..4 do
        place(
          owner,
          message,
          fact(owner, Integer.to_string(generation), "comment"),
          generation,
          %{
            visible: generation in [1, 3]
          }
        )
      end

    insert("unread_summaries", %{
      recipient_id: owner.recipient_id,
      stream: "notification",
      visible_unread_count: 1
    })

    assert confirm_all(owner.recipient_id, ref, "notification") == 1
    place(owner, message, fact(owner, "5", "comment"), 5)
    update_row("messages", message, latest_generation: 5, unread: true)
    update_row("unread_summaries", owner.recipient_id, visible_unread_count: 1)

    for member <- members do
      update_row("message_members", member, visible: true)
    end

    assert confirm_all(owner.recipient_id, ref, "notification") == 1

    assert Repo.one!(
             from(m in "messages",
               where: m.id == ^message,
               select: {m.read_through, m.latest_generation, m.unread, m.closed_at}
             ),
             prefix: @prefix
           ) ==
             {3, 5, true, nil}

    assert Repo.all(
             from(m in "message_members",
               where:
                 m.message_id == ^message and
                   m.active and m.visible and m.generation > 3,
               order_by: m.generation,
               select: m.generation
             ),
             prefix: @prefix
           ) == [4, 5]
  end

  test "去敏只清参与者，原发生、阅读和终局凭据仍可核对", %{owner: owner, other: other} do
    notice = fact(owner, "pa")
    message = single(owner, notice)
    member = place(owner, message, notice, nil, %{actor_id: other})
    update_row("messages", message, read_at: @now, unread: false)
    update_row("message_members", member, actor_id: nil)
    update_row("notice_facts", notice, withdrawn_at: @now)

    assert Repo.one!(
             from(m in "message_members", where: m.id == ^member, select: is_nil(m.actor_id)),
             prefix: @prefix
           )

    assert Repo.one!(
             from(m in "messages", where: m.id == ^message, select: not is_nil(m.read_at)),
             prefix: @prefix
           )

    reject(:foreign_key_violation, fn ->
      Repo.delete_all(from(f in "notice_facts", where: f.id == ^notice),
        prefix: @prefix,
        mode: :savepoint
      )
    end)

    reject(:unique_violation, fn -> fact(owner, "pa") end)
  end

  test "事务中断后事实、展示、成员及摘要一起回滚", %{owner: owner} do
    assert {:error, :interrupted} =
             Repo.transaction(fn ->
               notice = fact(owner, "pa")
               message = single(owner, notice)
               place(owner, message, notice, nil)

               insert("unread_summaries", %{
                 recipient_id: owner.recipient_id,
                 stream: "mention",
                 visible_unread_count: 1
               })

               Repo.rollback(:interrupted)
             end)

    for table <- ~w(notice_facts messages message_members unread_summaries) do
      assert Repo.aggregate(
               from(row in table, where: row.recipient_id == ^owner.recipient_id),
               :count,
               prefix: @prefix
             ) == 0
    end
  end

  # 小样本全量对照。真实组内确认、批量 SQL 和并发锁留给 MSG3。
  defp confirm_all(recipient, ref, stream) do
    operation = Ecto.UUID.dump!(ref)

    existing =
      from(r in "read_receipts",
        where: r.recipient_id == ^recipient and r.operation_ref == ^operation,
        select: {r.stream, r.affected_count}
      )

    case Repo.one(existing, prefix: @prefix) do
      {^stream, count} ->
        count

      {_, _} ->
        {:error, :conflict}

      nil ->
        rows =
          from(m in "messages",
            where:
              m.recipient_id == ^recipient and m.stream == ^stream and
                m.visible and m.unread
          )

        singles = from(m in rows, where: m.shape == "single")

        {single_count, nil} =
          Repo.update_all(singles, [set: [read_at: @now, unread: false]], prefix: @prefix)

        groups =
          Repo.all(from(m in rows, where: m.shape == "group", select: m.id), prefix: @prefix)

        Enum.each(groups, &confirm_group/1)
        count = single_count + length(groups)

        summary =
          from(s in "unread_summaries",
            where: s.recipient_id == ^recipient and s.stream == ^stream
          )

        Repo.update_all(summary, [inc: [visible_unread_count: -count]], prefix: @prefix)

        insert("read_receipts", %{
          recipient_id: recipient,
          stream: stream,
          operation_ref: operation,
          affected_count: count,
          completed_at: @now
        })

        count
    end
  end

  defp confirm_group(message) do
    members =
      from(m in "message_members",
        where: m.message_id == ^message and m.active,
        select: {m.generation, m.visible}
      )

    current = Repo.all(members, prefix: @prefix)
    upper = current |> Enum.filter(&elem(&1, 1)) |> Enum.map(&elem(&1, 0)) |> Enum.max()
    closed = if Enum.any?(current, &(elem(&1, 0) > upper)), do: nil, else: @now
    update_row("messages", message, read_through: upper, unread: false, closed_at: closed)
  end

  defp follow_fact(owner, follower_row) do
    ref = Integer.to_string(follower_row.id)

    notice =
      insert(
        "notice_facts",
        Map.merge(owner, %{
          occurrence_type: "follow",
          occurrence_ref: ref,
          occurred_at: follower_row.inserted_at
        })
      )

    reason_id = insert("notice_reasons", %{reason(notice, ref) | type: "follow"})
    {notice, reason_id}
  end

  defp fact(owner, ref, type \\ "resource_change") do
    insert(
      "notice_facts",
      Map.merge(owner, %{occurrence_type: type, occurrence_ref: ref, occurred_at: @now})
    )
  end

  defp reason(notice, instance) do
    %{
      notice_id: notice,
      type: "mention",
      instance_ref: instance,
      source_revision: 1,
      role_state: "proven",
      authorization_state: "allowed",
      inbox_generation: 1
    }
  end

  defp single(owner, notice) do
    insert(
      "messages",
      Map.merge(owner, %{
        shape: "single",
        stream: "mention",
        single_notice_id: notice,
        activity_at: @now,
        visible: true,
        unread: true
      })
    )
  end

  defp group(owner, overrides \\ %{}) do
    fields = %{
      shape: "group",
      stream: "notification",
      group_type: "reply",
      target_type: "comment",
      target_ref: "12",
      latest_generation: 1,
      read_through: 0,
      activity_at: @now,
      visible: true,
      unread: true
    }

    insert("messages", owner |> Map.merge(fields) |> Map.merge(overrides))
  end

  defp place(owner, message, notice, generation, overrides \\ %{}) do
    fields = %{
      message_id: message,
      notice_id: notice,
      occurred_at: @now,
      generation: generation,
      shape: if(generation == nil, do: "single", else: "group"),
      single_notice_id: if(generation == nil, do: notice)
    }

    insert("message_members", owner |> Map.merge(fields) |> Map.merge(overrides))
  end

  defp insert("unread_summaries" = table, attrs) do
    {1, nil} = Repo.insert_all(table, [timestamps(attrs)], prefix: @prefix, mode: :savepoint)
  end

  defp insert(table, attrs) do
    {1, [%{id: id}]} =
      Repo.insert_all(table, [timestamps(attrs)],
        prefix: @prefix,
        returning: [:id],
        mode: :savepoint
      )

    id
  end

  defp timestamps(attrs), do: Map.merge(attrs, %{inserted_at: @now, updated_at: @now})

  defp update_row(table, id, fields) do
    key = if table == "unread_summaries", do: :recipient_id, else: :id
    query = from(row in table, where: field(row, ^key) == ^id)
    assert {1, nil} = Repo.update_all(query, [set: fields], prefix: @prefix)
  end

  defp reject(code, fun) do
    error = assert_raise Postgrex.Error, fun
    assert error.postgres.code == code
  end
end
