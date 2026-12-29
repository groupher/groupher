defmodule GroupherServer.Test.Accounts.FollowDeliveryOrderTest do
  use GroupherServer.TestMate, async: false
  import Ecto.Query

  alias GroupherServer.{Accounts, Messaging, Pagi}
  alias Accounts.Fans.{Delivery, Fact}
  alias Accounts.Model.UserFollower
  alias Messaging.{NotificationAccess, NotificationRead, NotificationStore}
  alias Pagi.Params.Cursor

  for order <- ~w(AUB ABU UAB UBA BAU BUA) do
    test "INT-07 #{order} 只保留 B，迟到撤销与重放不改变已读" do
      {:ok, actor} = db_insert(:user)
      {:ok, recipient} = db_insert(:user)
      {:ok, other} = db_insert(:user)
      assert {:ok, _} = Accounts.follow_user(actor, recipient)
      first = relationship(actor, recipient)
      assert {:error, _} = Accounts.follow_user(actor, recipient)
      assert {:ok, _} = Accounts.unfollow_user(actor, recipient)
      assert {:ok, _} = Accounts.follow_user(actor, recipient)
      second = relationship(actor, recipient)
      assert first.id != second.id

      events = %{
        "A" => Fact.source("user_followed", Jason.encode!([first.id])),
        "U" => Fact.source("user_unfollowed", Jason.encode!([first.id])),
        "B" => Fact.source("user_followed", Jason.encode!([second.id]))
      }

      assert events["A"].payload == events["U"].payload
      assert events["B"].payload.relation_ref == second.id
      assert MapSet.size(MapSet.new(events, fn {_, event} -> event.meta.operation_ref end)) == 3
      authorize = &NotificationAccess.authorize(recipient.id, &1)

      for name <- String.graphemes(unquote(order)) do
        deliver(events[name], recipient.id)
      end

      assert {:ok, [%{id: message, actor_count: 1}]} = NotificationStore.page(recipient.id, 10)
      assert_member(message, actor.id, second.id)
      assert {:ok, %{notification: 1}} = NotificationRead.summary(recipient.id)
      assert {:ok, %{unread_total_count: 1}} = Accounts.Inbox.summary(recipient)
      assert {:ok, []} = NotificationStore.page(other.id, 10)
      assert {:ok, ref} = NotificationRead.reference(recipient.id, message, authorize)
      assert {:ok, 1} = NotificationRead.confirm(recipient.id, ref, authorize)
      assert {:ok, 0} = NotificationRead.confirm(recipient.id, ref, authorize)

      for name <- ~w(U A B) do
        deliver(events[name], recipient.id)
      end

      assert {:ok, [%{id: ^message, actor_count: 1}]} = NotificationStore.page(recipient.id, 10)
      assert_member(message, actor.id, second.id)
      assert {:ok, %{notification: 0}} = NotificationRead.summary(recipient.id)
      assert {:ok, %{unread_total_count: 0}} = Accounts.Inbox.summary(recipient)
      # 模拟旧投影与已读成员不一致，收件箱以实时授权及成员边界为准。
      summary =
        from(s in "unread_summaries",
          where: s.recipient_id == ^recipient.id and s.stream == "notification"
        )

      assert {1, _} =
               Repo.update_all(summary, [set: [visible_unread_count: 1]], prefix: "messaging")

      assert {:ok, %{notification: 1}} = NotificationRead.summary(recipient.id)

      assert {:ok, %{entries: [%{id: ^message, read: true}]}} =
               Accounts.Inbox.page(recipient, :notification, %Cursor{first: 10})

      assert {:ok, %{unread_total_count: 0}} = Accounts.Inbox.summary(recipient)
      assert relationship(actor, recipient).id == second.id
    end
  end

  defp assert_member(message, actor, relation_ref) do
    query =
      from(m in "message_members",
        join: n in "notice_facts",
        on: m.notice_id == n.id,
        where:
          m.message_id == ^message and m.active and m.visible and n.occurrence_type == "follow",
        select: {m.actor_id, n.occurrence_ref}
      )

    assert Repo.all(query, prefix: "messaging") == [{actor, to_string(relation_ref)}]
  end

  defp relationship(actor, recipient) do
    Repo.get_by!(UserFollower, user_id: recipient.id, follower_id: actor.id)
  end

  defp deliver(event, recipient) do
    assert {:ok, {:ok, :completed}} =
             Repo.transaction(fn ->
               Delivery.handle(event, %{item_key: Delivery.target_key(recipient)})
             end)
  end
end
