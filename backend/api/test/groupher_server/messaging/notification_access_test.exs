defmodule GroupherServer.Test.Messaging.NotificationAccessTest do
  @moduledoc "真实关系与原发生的站内授权核验。"

  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.{Accounts, Messaging}
  alias Accounts.Fans.Fact
  alias Accounts.Model.UserFollower
  alias Messaging.{NotificationAccess, NotificationStore}

  setup do
    {:ok, owner} = db_insert(:user)
    {:ok, actor} = db_insert(:user)
    {:ok, other} = db_insert(:user)
    %{owner: owner, actor: actor, other: other}
  end

  test "当前关系只授权原创建实例，取消后即使撤销投递未到也禁止旧事实", ctx do
    first = follow(ctx)
    assert {:ok, visible} = NotificationAccess.visible(ctx.owner.id, [first])
    assert visible == MapSet.new([first])
    assert {:error, :unavailable} = NotificationAccess.visible(ctx.other.id, [first])
    assert {:ok, _} = Accounts.unfollow_user(ctx.actor, ctx.owner)
    assert {:ok, empty} = NotificationAccess.visible(ctx.owner.id, [first])
    assert MapSet.size(empty) == 0

    next = follow(ctx)
    assert {:ok, current} = NotificationAccess.visible(ctx.owner.id, [first, next])
    assert current == MapSet.new([next])
    refute first == next
  end

  test "缺证和未接入来源不被当作已证明的空集合", ctx do
    event = %{
      recipient_id: ctx.owner.id,
      actor_id: ctx.actor.id,
      scope: {:binding, 17},
      source: {:upvote, "one", :article, Ecto.UUID.generate()},
      proof: :confirmed,
      occurred_at: DateTime.utc_now()
    }

    assert {:ok, [:created]} = NotificationStore.create_batch([event])
    id = notice(ctx.owner.id, "one")
    assert {:error, :unavailable} = NotificationAccess.visible(ctx.owner.id, [id])
    assert {:error, :unavailable} = NotificationAccess.visible(ctx.owner.id, [id + 1])

    assert {:error, :unavailable} =
             NotificationAccess.visible(ctx.owner.id, List.duplicate(id, 501))
  end

  defp follow(ctx) do
    assert {:ok, _} = Accounts.follow_user(ctx.actor, ctx.owner)
    row = Repo.get_by!(UserFollower, user_id: ctx.owner.id, follower_id: ctx.actor.id)
    assert {:ok, source} = Fact.capture(:user_followed, row, Ecto.UUID.generate())

    event = %{
      recipient_id: ctx.owner.id,
      actor_id: ctx.actor.id,
      scope: {:none, 0},
      source: {:follow, source.payload.relation_ref},
      proof: :confirmed,
      occurred_at: source.meta.occurred_at
    }

    assert {:ok, {:ok, :created}} =
             Repo.transaction(fn ->
               Messaging.record_follow_fact_in_transaction(event, source.payload)
             end)

    notice(ctx.owner.id, to_string(row.id))
  end

  defp notice(recipient, ref) do
    query =
      from(n in "notice_facts",
        where: n.recipient_id == ^recipient and n.occurrence_ref == ^ref,
        select: n.id
      )

    Repo.one!(query, prefix: "messaging")
  end
end
