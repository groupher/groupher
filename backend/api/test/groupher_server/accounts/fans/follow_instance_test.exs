defmodule GroupherServer.Test.Accounts.FollowInstanceTest do
  use ExUnit.Case, async: false

  import Ecto.Query
  import GroupherServer.Support.Factory

  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{Accounts, EventHub, Jobs, Repo}
  alias Accounts.Fans.Fact
  alias Accounts.Model.{Achievement, User, UserFollower, UserFollowing}

  setup context do
    if context[:committed] do
      Sandbox.unboxed_run(Repo, fn ->
        users = [new_user(), new_user(), new_user()]
        ids = Enum.map(users, & &1.id)

        on_exit(fn ->
          Sandbox.unboxed_run(Repo, fn ->
            # 只清理本例双方账号生成的关注事实。已删除的关系也有原事件。
            events =
              from(e in EventHub.Model.Event,
                where: e.type in ["user_followed", "user_unfollowed"],
                where: fragment("(?->>'actor')::bigint", e.payload) in ^ids,
                where: fragment("(?->>'recipient')::bigint", e.payload) in ^ids
              )

            event_ids = Repo.all(from(e in events, select: e.id))
            Repo.delete_all(from(w in EventHub.Model.WorkItem, where: w.event_id in ^event_ids))
            Repo.delete_all(events)
            refute Repo.exists?(events)

            Repo.delete_all(from(f in UserFollowing, where: f.user_id in ^ids))
            Repo.delete_all(from(f in UserFollower, where: f.user_id in ^ids))
            Repo.delete_all(from(a in Achievement, where: a.user_id in ^ids))
            # 账号受物理删除保护，仅清除本例关系和成就。
          end)
        end)

        [actor, recipient, other] = users
        %{actor: actor, recipient: recipient, other: other}
      end)
    else
      :ok = Sandbox.checkout(Repo)
      %{actor: new_user(), recipient: new_user()}
    end
  end

  defp new_user do
    login = "follow_" <> String.slice(Ecto.UUID.generate(), 0, 16)
    {:ok, user} = db_insert(:user, login: login)
    user
  end

  test "关注提交后合并待执行唤醒，已经扫描的任务不吞掉后续变更", ctx do
    enable_jobs()
    start_supervised!({Oban, repo: Repo, testing: :manual, queues: false, plugins: false})

    {:ok, community} = mock_community(new_user())
    community_id = to_string(community.id)

    event_ids =
      Repo.all(
        from(e in GroupherServer.CMS.Outbox.Event,
          where: e.resource_type == "community" and e.resource_id == ^community_id,
          select: e.id
        )
      )

    unrelated =
      Enum.flat_map(event_ids, fn event_id ->
        Repo.all(
          from(j in Oban.Job,
            where:
              j.worker == "GroupherServer.Jobs.CMSOutboxCommunity" and j.state == "available",
            where: j.args["event_id"] == ^event_id
          )
        )
      end)

    assert unrelated != []

    assert {:ok, _} = Accounts.follow_user(ctx.actor, ctx.recipient)
    first = relationship(ctx.actor, ctx.recipient)
    source = Fact.source("user_followed", Jason.encode!([first.id]))

    wake =
      claim_job("GroupherServer.Jobs.EventHubWake", %{
        "operation_ref" => source.meta.operation_ref
      })

    assert wake.worker == "GroupherServer.Jobs.EventHubWake"
    assert wake.args["operation_ref"] == source.meta.operation_ref
    assert {:ok, 1} = Jobs.EventHubWake.perform(wake)
    consume_args = %{"isolated" => false, "listener" => "follow_notice", "partition" => 0}
    consumer = claim_job("GroupherServer.Jobs.EventHubConsume", consume_args)
    assert {:ok, 1} = Jobs.EventHubConsume.perform(consumer)

    # 两个 Job 均已完成扫描，尚未由 Oban 写入完成状态。
    assert {:ok, _} = Accounts.unfollow_user(ctx.actor, ctx.recipient)
    assert {:ok, _} = Accounts.follow_user(ctx.actor, ctx.recipient)
    assert {:error, _} = Accounts.follow_user(ctx.actor, ctx.recipient)
    removed = Fact.source("user_unfollowed", Jason.encode!([first.id]))
    rebuilt = relationship(ctx.actor, ctx.recipient)
    added = Fact.source("user_followed", Jason.encode!([rebuilt.id]))
    removed_ref = removed.meta.operation_ref
    added_ref = added.meta.operation_ref

    queued_wakes =
      from(j in Oban.Job,
        where: j.queue == "cms_outbox" and j.worker == ^wake.worker and j.state == "available",
        where: j.args["operation_ref"] == ^removed_ref or j.args["operation_ref"] == ^added_ref
      )

    assert Repo.aggregate(queued_wakes, :count) == 1
    next = claim_job(wake.worker, %{"operation_ref" => removed.meta.operation_ref})
    assert next.worker == wake.worker and next.id != wake.id
    assert {:ok, 1} = Jobs.EventHubWake.perform(next)
    successor = claim_job(consumer.worker, consume_args)
    assert successor.worker == consumer.worker and successor.id != consumer.id
    assert {:ok, 2} = Jobs.EventHubConsume.perform(successor)

    assert {:ok, %{notification: 1}} =
             GroupherServer.Messaging.NotificationRead.summary(ctx.recipient.id)

    for job <- [wake, consumer, next, successor] do
      assert :ok = Oban.Engines.Basic.complete_job(Oban.config(), job)
    end

    for job <- unrelated do
      assert Repo.get!(Oban.Job, job.id) == job
    end

    assert Repo.get!(EventHub.Model.Event, source.id).dispatch_status == :dispatched
    assert_projection(ctx.actor, ctx.recipient, 1)
  end

  test "外层回滚不留提示，唤醒不可用仍保留已提交事实", ctx do
    enable_jobs()
    start_supervised!({Oban, repo: Repo, testing: :manual, queues: false, plugins: false})

    assert {:error, :aborted} =
             Repo.transact_result(fn ->
               assert {:ok, _} = Accounts.follow_user(ctx.actor, ctx.recipient)
               row = relationship(ctx.actor, ctx.recipient)
               source = Fact.source("user_followed", Jason.encode!([row.id]))
               ref = source.meta.operation_ref
               refute Repo.exists?(from(j in Oban.Job, where: j.args["operation_ref"] == ^ref))
               {:error, :aborted}
             end)

    refute Repo.get_by(UserFollower, follower_id: ctx.actor.id, user_id: ctx.recipient.id)
    assert :ok = stop_supervised(Oban)
    assert is_nil(Oban.whereis(Oban))
    assert {:ok, _} = Accounts.follow_user(ctx.actor, ctx.recipient)
    row = relationship(ctx.actor, ctx.recipient)
    source = Fact.source("user_followed", Jason.encode!([row.id]))
    assert Repo.get!(EventHub.Model.Event, source.id).dispatch_status == :pending
    assert_projection(ctx.actor, ctx.recipient, 1)
  end

  defp enable_jobs do
    previous = Application.fetch_env!(:groupher_server, :env)
    Application.put_env(:groupher_server, :env, :dev)
    on_exit(fn -> Application.put_env(:groupher_server, :env, previous) end)
  end

  defp claim_job(worker, args) do
    queued =
      Repo.one!(
        from(j in Oban.Job,
          where: j.queue == "cms_outbox" and j.worker == ^worker and j.state == "available",
          where: j.args == ^args
        )
      )

    # 本例验证 executing 不参与唤醒合并。只领取本次的原任务，避免改变共享队列里其他任务。
    assert {1, [job]} =
             Repo.update_all(
               from(j in Oban.Job,
                 where: j.id == ^queued.id and j.state == "available",
                 select: j
               ),
               set: [state: "executing", attempted_at: DateTime.utc_now(:microsecond)],
               inc: [attempt: 1]
             )

    job
  end

  test "真实关注、取消、重建分配独立实例并且只保留一次成就", context do
    %{actor: actor, recipient: recipient} = context
    assert {:ok, _} = Accounts.follow_user(actor, recipient)
    first = relationship(actor, recipient)
    assert first.id > 0
    assert %DateTime{} = first.inserted_at
    operation = Ecto.UUID.generate()
    assert {:ok, created} = Fact.capture(:user_followed, first, operation)
    assert created.meta.operation_ref == operation
    assert created.meta.occurred_at == first.inserted_at

    assert created.payload == %{
             actor: actor.id,
             recipient: recipient.id,
             relation_ref: first.id,
             created: DateTime.to_unix(first.inserted_at)
           }

    assert_projection(actor, recipient, 1)

    assert {:error, _} = Accounts.follow_user(actor, recipient)
    assert first == relationship(actor, recipient)
    assert_projection(actor, recipient, 1)

    assert {:ok, _} = Accounts.unfollow_user(actor, recipient)
    refute Repo.get(UserFollower, first.id)
    cancellation = Ecto.UUID.generate()
    assert {:ok, removed} = Fact.capture(:user_unfollowed, first, cancellation)
    assert removed.payload == created.payload
    assert removed.meta.operation_ref == cancellation
    assert DateTime.compare(removed.meta.occurred_at, first.inserted_at) != :lt
    assert {:error, _} = Accounts.unfollow_user(actor, recipient)
    assert_projection(actor, recipient, 0)

    assert {:ok, _} = Accounts.follow_user(actor, recipient)
    second = relationship(actor, recipient)
    assert second.id > first.id
    operation_b = Ecto.UUID.generate()
    assert {:ok, rebuilt} = Fact.capture(:user_followed, second, operation_b)
    assert rebuilt.meta.operation_ref == operation_b

    assert rebuilt.payload == %{
             created.payload
             | relation_ref: second.id,
               created: DateTime.to_unix(second.inserted_at)
           }

    refute removed.payload.relation_ref == rebuilt.payload.relation_ref
    assert_projection(actor, recipient, 1)
  end

  test "自关注、缺失目标和反向取消不改变双方关系", context do
    %{actor: actor, recipient: recipient} = context
    assert {:error, _} = Accounts.follow_user(actor, actor)
    assert {:error, _} = Accounts.follow_user(actor, %{recipient | login: Ecto.UUID.generate()})
    assert {:error, _} = Accounts.follow_user(%{actor | login: recipient.login}, recipient)
    assert {:error, _} = Accounts.follow_user(actor, %{recipient | id: recipient.id + 1})
    assert {:ok, _} = Accounts.follow_user(actor, recipient)
    original = relationship(actor, recipient)
    assert {:error, _} = Accounts.unfollow_user(recipient, actor)
    assert original == relationship(actor, recipient)
    assert_projection(actor, recipient, 1)
  end

  test "不完整的关系与无效操作引用不能产生事实", %{actor: actor, recipient: recipient} do
    assert {:ok, _} = Accounts.follow_user(actor, recipient)
    original = relationship(actor, recipient)
    operation = Ecto.UUID.generate()
    assert {:error, :invalid_follow_fact} = Fact.capture(:user_followed, original, "invalid")

    assert {:error, :invalid_follow_fact} =
             Fact.capture(:user_followed, %{original | id: nil}, operation)

    assert {:error, :invalid_follow_fact} =
             Fact.capture(:user_unfollowed, %{original | inserted_at: nil}, operation)
  end

  @tag :committed
  @tag skip: System.get_env("TEST_REF_ISOLATED") != "1"
  test "两条独立连接并发增删同一目标，双方资料和成就不丢失", context do
    %{actor: actor, recipient: recipient, other: other} = context

    assert [{:ok, _}, {:ok, _}] =
             race(
               fn -> Accounts.follow_user(actor, recipient) end,
               fn -> Accounts.follow_user(other, recipient) end
             )

    Sandbox.unboxed_run(Repo, fn ->
      target = Repo.get!(User, recipient.id)
      assert target.followers_count == 2
      assert Enum.sort(target.meta.follower_user_ids) == Enum.sort([actor.id, other.id])
      assert Repo.get_by!(Achievement, user_id: recipient.id).followers_count == 2
    end)

    assert [{:ok, _}, {:ok, _}] =
             race(
               fn -> Accounts.unfollow_user(other, recipient) end,
               fn -> Accounts.unfollow_user(actor, recipient) end
             )

    Sandbox.unboxed_run(Repo, fn ->
      assert_projection(actor, recipient, 0)
      assert_projection(other, recipient, 0)
    end)
  end

  @tag :committed
  @tag skip: System.get_env("TEST_REF_ISOLATED") != "1"
  test "同一关系只成功一次，反向写入按相同顺序锁定双方", context do
    %{actor: actor, recipient: recipient} = context
    follow = fn -> Accounts.follow_user(actor, recipient) end
    results = race(follow, follow)
    assert Enum.count(results, &match?({:ok, _}, &1)) == 1
    assert Enum.count(results, &match?({:error, _}, &1)) == 1
    Sandbox.unboxed_run(Repo, fn -> assert_projection(actor, recipient, 1) end)

    assert [{:ok, _}, {:ok, _}] =
             race(
               fn -> Accounts.unfollow_user(actor, recipient) end,
               fn -> Accounts.follow_user(recipient, actor) end
             )

    Sandbox.unboxed_run(Repo, fn ->
      assert_projection(actor, recipient, 0)
      assert_projection(recipient, actor, 1)
    end)
  end

  defp race(left, right) do
    parent = self()

    tasks =
      Enum.map([left, right], fn operation ->
        Task.async(fn ->
          Sandbox.unboxed_run(Repo, fn ->
            send(parent, {:ready, self()})

            receive do
              :start -> operation.()
            end
          end)
        end)
      end)

    assert_receive {:ready, first}, 5_000
    assert_receive {:ready, second}, 5_000
    send(first, :start)
    send(second, :start)
    Task.await_many(tasks, 10_000)
  end

  defp relationship(actor, recipient) do
    Repo.get_by!(UserFollower, user_id: recipient.id, follower_id: actor.id)
  end

  defp assert_projection(actor, recipient, count) do
    actor = Repo.get!(User, actor.id)
    recipient = Repo.get!(User, recipient.id)
    achievement = Repo.get_by!(Achievement, user_id: recipient.id)
    assert actor.followings_count == count
    assert recipient.followers_count == count
    assert length(actor.meta.following_user_ids) == count
    assert length(recipient.meta.follower_user_ids) == count
    assert recipient.id in actor.meta.following_user_ids == (count == 1)
    assert actor.id in recipient.meta.follower_user_ids == (count == 1)
    assert achievement.followers_count == count
    assert achievement.reputation == count * Accounts.Config.achieve_follow_weight()
    reverse = Repo.get_by(UserFollowing, user_id: actor.id, following_id: recipient.id)
    assert is_nil(reverse) == (count == 0)
  end
end
