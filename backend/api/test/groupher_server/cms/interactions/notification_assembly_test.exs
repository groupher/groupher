defmodule GroupherServer.Test.CMS.Interactions.NotificationAssemblyTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.{CMS, EventHub, Messaging, Repo}
  alias CMS.Interactions.{Consumers.Effects, InboxOrigin}
  alias CMS.Interactions.Model.{ConsumerTodo, InteractionEvent, NoticeOrigin}
  alias CMS.Model.CommandReceipt
  alias CMS.Outbox.{InteractionDispatcher, InteractionQueue}

  setup do
    keys = [:event_hub_live_scopes, :interaction_inbox_live, :interaction_inbox_joint]
    previous = Map.new(keys, &{&1, Application.fetch_env(:groupher_server, &1)})

    on_exit(fn ->
      Enum.each(previous, fn
        {key, {:ok, value}} -> Application.put_env(:groupher_server, key, value)
        {key, :error} -> Application.delete_env(:groupher_server, key)
      end)

      EventHub.install_registry!()
    end)

    Application.put_env(:groupher_server, :interaction_inbox_joint, false)
    Application.put_env(:groupher_server, :interaction_inbox_live, true)
    :ok
  end

  test "声明互动通知但缺真实 scope 时，事件与领取均关闭" do
    select_scopes([])
    assert {:error, :event_hub_disabled} = InboxOrigin.mode()
    assert {:error, :event_hub_disabled} = Effects.run(:notification)

    {_, post, _, _owner} = mock_article(:post)
    {:ok, actor} = db_insert(:user)
    command = Ecto.UUID.generate()

    assert {:error, _} = CMS.Interactions.upvote(post, actor, command)
    refute Repo.get_by(CommandReceipt, command_id: command)
    refute Repo.get_by(InteractionEvent, article_ref: post.id, type: :upvote)
    refute Repo.get_by(NoticeOrigin, article_ref: post.id)
  end

  test "正式 scope 恢复过期通知领取，同一原事实不写旧通知" do
    select_scopes([:interaction])
    assert {:ok, :live} = InboxOrigin.mode()
    {_, post, _, owner} = mock_article(:post)
    {:ok, actor} = db_insert(:user)
    first = change(post, actor, :upvote)
    remove = change(post, actor, :undo_upvote)
    current = change(post, actor, :upvote)

    assert %{remove_event_id: remove_id} = Repo.get!(NoticeOrigin, first.fact_ref)
    assert remove_id == remove.id
    assert {:ok, _} = InteractionDispatcher.dispatch()
    assert {:ok, claims} = InteractionQueue.claim("notification")
    ids = [first.id, remove.id, current.id]
    expired = Enum.filter(claims, &(&1.event_id in ids))
    assert Enum.sort(Enum.map(expired, & &1.event_id)) == Enum.sort(ids)

    for claim <- expired do
      Repo.update!(Ecto.Changeset.change(claim, lease_until: ~U[2000-01-01 00:00:00Z]))
    end

    assert {:ok, [_ | _]} = Effects.run(:notification)
    assert {:ok, []} = Effects.run(:notification)
    assert {:error, :stale_interaction_claim} = InteractionQueue.lock_batch(expired)

    assert 3 ==
             Repo.aggregate(
               from(t in ConsumerTodo,
                 where: t.consumer == "notification" and t.event_id in ^ids and t.status == :done
               ),
               :count
             )

    assert {:ok, %{entries: [%{actor_count: 1}]}} =
             Messaging.inbox_page(owner.id, :notification, 10, nil)

    assert {:ok, %{unread_total_count: 1}} = Messaging.inbox_summary(owner.id)
    refute Repo.get_by(Messaging.Model.Notice, article_id: post.id, user_id: owner.id)
  end

  defp select_scopes(scopes) do
    Application.put_env(:groupher_server, :event_hub_live_scopes, scopes)
    EventHub.install_registry!()
  end

  defp change(post, actor, operation) do
    command = Ecto.UUID.generate()
    assert {:ok, _} = apply(CMS.Interactions, operation, [post, actor, command])
    receipt = Repo.get_by!(CommandReceipt, command_id: command)
    Repo.get_by!(InteractionEvent, operation_ref: receipt.operation_ref)
  end
end
