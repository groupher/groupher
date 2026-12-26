defmodule GroupherServer.Test.Messaging.NotificationTerminalTest do
  @moduledoc "互动依据的终局、迟到与授权代次反例。"

  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.Messaging
  alias Messaging.{NotificationRead, NotificationStore}

  @prefix "messaging"
  @proof %{role: :proven, authorized: true, revoked: false, inbox: {3, 3}, email: nil}
  @reply {:reply, "r1"}
  @sub {:subscription, "s1"}

  setup do
    {:ok, recipient} = db_insert(:user)
    {:ok, actor} = db_insert(:user)

    event = %{
      recipient_id: recipient.id,
      actor_id: actor.id,
      scope: {:binding, 1},
      proof: :confirmed,
      source: {:comment, 1, :reply, 9, %{@reply => @proof}},
      occurred_at: DateTime.utc_now()
    }

    %{event: event, owner: recipient.id}
  end

  test "批量认领保留已撤提及终局，迟到确认不换流", %{event: event, owner: owner} do
    mention = {:mention, Ecto.UUID.generate()}
    first = evidence(event, %{@reply => @proof, mention => %{@proof | revoked: true}})
    assert {:ok, [:created]} = NotificationStore.create_batch([first])

    assert {:ok, :notification} =
             NotificationStore.reconcile(evidence(event, %{@reply => @proof, mention => @proof}))

    assert {:ok, []} = NotificationStore.page(owner, 10, "mention")
    assert {:ok, [%{shape: "group"}]} = NotificationStore.page(owner, 10)
    assert {"mention", nil, true} in reasons(owner)
  end

  test "先撤订阅后迟到，已有互动保留终局", %{event: event, owner: owner} do
    assert {:ok, [:created]} = NotificationStore.create_batch([event])

    assert {:ok, :withdrawn} =
             NotificationStore.withdraw_subscription(
               %{event | proof: :subscription_withdrawn},
               "s1"
             )

    assert {:ok, :unchanged} =
             NotificationStore.withdraw_subscription(
               %{event | proof: :subscription_withdrawn},
               "s1"
             )

    late = evidence(event, %{@reply => @proof, @sub => @proof})
    assert {:ok, [:replayed]} = NotificationStore.create_batch([late])
    assert {"subscription", nil, true} in reasons(owner)
    assert {:ok, %{notification: 1}} = NotificationRead.summary(owner)
  end

  test "订阅撤销先于 Notice，迟到的合法互动可单独入组", %{event: event, owner: owner} do
    assert {:ok, :withdrawn} =
             NotificationStore.withdraw_subscription(
               %{event | proof: :subscription_withdrawn},
               "s1"
             )

    assert {:ok, []} = NotificationStore.page(owner, 10)

    assert {:ok, [:created]} =
             NotificationStore.create_batch([
               evidence(event, %{@reply => @proof, @sub => @proof})
             ])

    assert {"subscription", nil, true} in reasons(owner)
    assert {:ok, [%{shape: "group"}]} = NotificationStore.page(owner, 10)
  end

  test "最后一个订阅撤销后无展示和角标，迟到不能恢复", %{event: event, owner: owner} do
    single = evidence(event, %{@sub => @proof})
    assert {:ok, :notification} = NotificationStore.reconcile(single)

    assert {:ok, :withdrawn} =
             NotificationStore.withdraw_subscription(
               %{single | proof: :subscription_withdrawn},
               "s1"
             )

    assert {:ok, []} = NotificationStore.page(owner, 10)
    assert {:ok, %{notification: 0}} = NotificationRead.summary(owner)
    assert {:ok, :withdrawn} = NotificationStore.reconcile(single)
    assert {:ok, []} = NotificationStore.page(owner, 10)
  end

  test "永久撤销最后成员关闭原组，临时隐藏保留开放位", %{event: event, owner: owner} do
    assert {:ok, [:created]} = NotificationStore.create_batch([event])
    assert {:ok, [%{id: id}]} = NotificationStore.page(owner, 10)
    assert {:ok, :hidden} = NotificationStore.visibility(%{event | proof: :hidden})
    assert {:ok, :visible} = NotificationStore.visibility(%{event | proof: :visible})
    assert {:ok, [%{id: ^id}]} = NotificationStore.page(owner, 10)

    assert {:ok, :withdrawn} =
             NotificationStore.reconcile(evidence(event, %{@reply => %{@proof | revoked: true}}))

    assert {:ok, []} = NotificationStore.page(owner, 10)
    assert {:ok, %{notification: 0}} = NotificationRead.summary(owner)
    next = %{event | source: {:comment, 2, :reply, 9, %{{:reply, "r2"} => @proof}}}
    assert {:ok, [:created]} = NotificationStore.create_batch([next])
    assert {:ok, [%{id: fresh}]} = NotificationStore.page(owner, 10)
    refute fresh == id
    assert {:ok, :withdrawn} = NotificationStore.reconcile(event)
    assert {:ok, [%{id: ^fresh}]} = NotificationStore.page(owner, 10)
  end

  test "独立依据保留原站内启用代次", %{event: event, owner: owner} do
    assert {:ok, [:created]} =
             NotificationStore.create_batch([
               evidence(event, %{@reply => @proof, @sub => %{@proof | inbox: {7, 7}}})
             ])

    assert Enum.sort(reasons(owner)) == [{"reply", 3, false}, {"subscription", 7, false}]
  end

  test "已确认订阅在后续批次被撤销，旧证明不能恢复", %{event: event, owner: owner} do
    active = evidence(event, %{@reply => @proof, @sub => @proof})
    ended = evidence(event, %{@reply => @proof, @sub => %{@proof | revoked: true}})
    assert {:ok, [:created]} = NotificationStore.create_batch([active])
    assert {:ok, [:updated]} = NotificationStore.create_batch([ended])
    assert {:ok, [:replayed]} = NotificationStore.create_batch([active])
    assert {"subscription", 3, true} in reasons(owner)
    assert {:ok, %{notification: 1}} = NotificationRead.summary(owner)
  end

  test "同一已确认依据的代次变化拒绝整批，保留首次确认", %{event: event, owner: owner} do
    active = evidence(event, %{@reply => @proof, @sub => @proof})
    changed = evidence(event, %{@reply => @proof, @sub => %{@proof | inbox: {4, 4}}})
    assert {:ok, [:created]} = NotificationStore.create_batch([active])
    assert {:error, :identity_conflict} = NotificationStore.create_batch([changed])
    assert {"subscription", 3, false} in reasons(owner)
    assert {:ok, %{notification: 1}} = NotificationRead.summary(owner)
  end

  defp evidence(event, reasons), do: %{event | source: {:comment, 1, :reply, 9, reasons}}

  defp reasons(owner) do
    Repo.all(
      from(r in "notice_reasons",
        join: n in "notice_facts",
        on: n.id == r.notice_id,
        where: n.recipient_id == ^owner,
        select: {r.type, r.inbox_generation, not is_nil(r.revoked_at)}
      ),
      prefix: @prefix
    )
  end
end
