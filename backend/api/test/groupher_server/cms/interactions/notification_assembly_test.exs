defmodule GroupherServer.Test.CMS.Interactions.NotificationAssemblyTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.{CMS, EventHub, Messaging, Repo}
  alias CMS.Interactions.Consumers.Effects
  alias CMS.Interactions.Model.{ConsumerTodo, InteractionEvent, NoticeOrigin}
  alias CMS.Model.CommandReceipt
  alias CMS.Outbox.{InteractionDispatcher, InteractionQueue}

  setup do
    previous = Application.fetch_env(:groupher_server, :event_hub_live_scopes)

    on_exit(fn ->
      case previous do
        {:ok, scopes} -> Application.put_env(:groupher_server, :event_hub_live_scopes, scopes)
        :error -> Application.delete_env(:groupher_server, :event_hub_live_scopes)
      end

      EventHub.install_registry!()
    end)

    :ok
  end

  test "旧传输缺少原证明时保留失败，不写任一信箱" do
    select_scopes([])
    {_, post, _, owner} = mock_article(:post)
    {:ok, actor} = db_insert(:user)
    event = change(post, actor, :upvote)
    Repo.delete!(Repo.get!(NoticeOrigin, event.fact_ref))
    assert {:ok, _} = InteractionDispatcher.dispatch()
    assert {:ok, _} = Effects.run(:notification)

    assert %{status: :pending, attempts: 1} =
             Repo.get_by!(ConsumerTodo, event_id: event.id, consumer: "notification")

    assert {:ok, %{entries: []}} = Messaging.inbox_page(owner.id, :notification, 10, nil)
    refute Repo.get_by(Messaging.Model.Notice, article_id: post.id, user_id: owner.id)
  end

  for scopes <- [[], [:interaction]] do
    test "过期通知领取只写统一原证存储 #{inspect(scopes)}" do
      select_scopes(unquote(scopes))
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
                   where:
                     t.consumer == "notification" and t.event_id in ^ids and t.status == :done
                 ),
                 :count
               )

      assert {:ok, %{entries: [%{actor_count: 1}]}} =
               Messaging.inbox_page(owner.id, :notification, 10, nil)

      assert {:ok, %{unread_total_count: 1}} = Messaging.inbox_summary(owner.id)
      refute Repo.get_by(Messaging.Model.Notice, article_id: post.id, user_id: owner.id)
    end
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
