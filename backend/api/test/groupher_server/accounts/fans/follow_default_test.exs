defmodule GroupherServer.Test.Accounts.FollowDefaultRegistryTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  import GroupherServer.Support.Factory
  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{Accounts, EventHub, Jobs, Messaging, Repo}
  alias Accounts.Fans.{Delivery, Effects, Fact}
  alias Accounts.Model.UserFollower
  alias EventHub.Model.{Event, WorkItem}

  @wake "GroupherServer.Jobs.EventHubWake"
  @consume "GroupherServer.Jobs.EventHubConsume"
  @old "GroupherServer.Jobs.AccountEvent"

  setup do
    before = Application.get_env(:groupher_server, :event_hub_live_scopes, [])
    old_env = Application.fetch_env!(:groupher_server, :env)

    on_exit(fn ->
      Application.put_env(:groupher_server, :event_hub_live_scopes, before)
      Application.put_env(:groupher_server, :env, old_env)
      EventHub.install_registry!()
    end)

    :ok
  end

  test "正式快照驱动真实默认补扫和领取，回滚无残留" do
    registry = configure([:follow])
    assert {:ok, ^registry} = EventHub.live_registry(:follow)
    assert {:error, :event_hub_disabled} = EventHub.live_registry(:interaction)
    assert {:error, :unknown_event_hub_scope} = EventHub.live_registry(:foo)

    :ok = Sandbox.mode(Repo, :auto)
    on_exit(fn -> Sandbox.mode(Repo, :manual) end)

    Sandbox.unboxed_run(Repo, fn ->
      actor = user()
      recipient = user()

      opts = [
        repo: Repo,
        testing: :disabled,
        peer: {Oban.Peers.Isolated, []},
        queues: [cms_outbox: 5],
        plugins: [{Oban.Plugins.Cron, crontab: []}]
      ]

      start_supervised!({Oban, Jobs.event_hub_options(registry, opts)})
      assert %{limit: 5} = Oban.check_queue(queue: :cms_outbox)
      Application.put_env(:groupher_server, :env, :dev)

      assert {:error, :rollback} =
               Repo.transact_result(fn ->
                 assert {:ok, _} = Accounts.follow_user(actor, recipient)
                 {:error, :rollback}
               end)

      assert owned(actor) == []

      assert Repo.aggregate(
               from(j in Oban.Job,
                 where: j.worker == ^@old and j.args["from_user_id"] == ^actor.id
               ),
               :count
             ) == 0

      assert {:error, :follow_legacy_disabled} =
               Effects.deliver_event(:follow, recipient.id, actor.id)

      pairs =
        for {call, type, unread} <- [
              {&Accounts.follow_user/2, "user_followed", 1},
              {&Accounts.unfollow_user/2, "user_unfollowed", 0},
              {&Accounts.follow_user/2, "user_followed", 1}
            ] do
          before = MapSet.new(owned(actor), & &1.id)
          assert {:ok, _} = call.(actor, recipient)
          assert [source] = Enum.reject(owned(actor), &MapSet.member?(before, &1.id))
          assert source.type == type

          wait_until(fn ->
            Repo.get!(Event, source.id).dispatch_status == :dispatched and
              match?(
                %{status: :completed},
                Repo.get_by(WorkItem, event_id: source.id, listener_key: "follow_notice")
              )
          end)

          wake =
            Repo.one!(
              from(j in Oban.Job,
                where: j.worker == ^@wake and j.args["operation_ref"] == ^source.operation_ref
              )
            )

          assert wake.meta["cron"] == nil
          assert {:ok, counts} = Messaging.NotificationRead.summary(recipient.id)
          assert counts.notification == unread
          {type, source.payload["relation_ref"], source.operation_ref}
        end

      assert [{_, first, _}, {_, first, _}, {_, second, _}] = pairs
      assert first != second
      assert Repo.get_by!(UserFollower, follower_id: actor.id, user_id: recipient.id).id == second
      operations = Enum.map(pairs, &elem(&1, 2))

      wait_until(fn ->
        not Repo.exists?(
          from(j in Oban.Job,
            where:
              j.worker == ^@wake and j.args["operation_ref"] in ^operations and
                j.state != "completed"
          )
        )
      end)

      assert Repo.exists?(
               from(j in Oban.Job,
                 where:
                   j.worker == ^@consume and j.args["listener"] == "follow_notice" and
                     j.state == "completed"
               )
             )
    end)
  end

  test "关闭范围时原关系在事务内只交付一次，旧任务保留缺证错误" do
    configure([])
    assert {:error, :event_hub_disabled} = EventHub.live_registry(:follow)
    :ok = Sandbox.checkout(Repo)
    actor = user()
    recipient = user()

    assert {:ok, _} = Accounts.follow_user(actor, recipient)
    assert [source] = owned(actor)
    assert source.expected_routes == %{"unused_reason" => "原事务交付"}
    assert source.dispatch_status == :dispatched
    assert {:ok, %{notification: 1}} = Messaging.NotificationRead.summary(recipient.id)

    assert {:ok, :completed} =
             Repo.transact_result(fn ->
               with {:ok, original} <- Fact.verify(source) do
                 Delivery.handle(original, %{item_key: Delivery.target_key(recipient.id)})
               end
             end)

    assert {:ok, %{notification: 1}} = Messaging.NotificationRead.summary(recipient.id)

    assert {:error, :follow_origin_unverified} =
             Effects.deliver_event(:follow, recipient.id, actor.id)

    assert {:ok, _} = Accounts.unfollow_user(actor, recipient)
    assert {:ok, %{notification: 0}} = Messaging.NotificationRead.summary(recipient.id)
    assert {:ok, _} = Accounts.follow_user(actor, recipient)

    assert [first, second] = for(event <- owned(actor), event.type == "user_followed", do: event)
    assert first.business_key != second.business_key
    assert {:ok, %{notification: 1}} = Messaging.NotificationRead.summary(recipient.id)

    refute Repo.exists?(
             from(j in Oban.Job,
               where: j.worker == ^@old and j.args["from_user_id"] == ^actor.id
             )
           )
  end

  defp user() do
    {:ok, user} = db_insert(:user)
    user
  end

  defp configure(scopes) do
    Application.put_env(:groupher_server, :event_hub_live_scopes, scopes)
    EventHub.install_registry!()
  end

  defp owned(actor) do
    Repo.all(
      from(e in Event,
        where:
          e.type in ["user_followed", "user_unfollowed"] and
            fragment("?->>'actor' = ?", e.payload, ^Integer.to_string(actor.id))
      )
    )
  end

  defp wait_until(check) do
    deadline = System.monotonic_time(:millisecond) + 10_000
    wait_until(check, deadline)
  end

  defp wait_until(check, deadline) do
    unless check.() do
      assert System.monotonic_time(:millisecond) < deadline
      Process.sleep(50)
      wait_until(check, deadline)
    end
  end
end
