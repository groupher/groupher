defmodule GroupherServer.Test.Messaging.NotificationRaceTest do
  @moduledoc "MSG2.2 使用独立连接验证候选写入与终局撤销。"

  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.Messaging
  alias Messaging.{NotificationRead, NotificationScan, NotificationStore}

  @prefix "messaging"

  defp article_uuid(index), do: Ecto.UUID.load!(<<index::128>>)

  setup do
    ids =
      Sandbox.unboxed_run(Repo, fn ->
        for _ <- 1..3 do
          login = "msg_" <> String.slice(Ecto.UUID.generate(), 0, 8)
          {:ok, user} = db_insert(:user, %{login: login})
          user.id
        end
      end)

    [owner, actor, peer] = ids

    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        Repo.transaction(fn ->
          notices = from(n in "notice_facts", where: n.recipient_id == ^owner, select: n.id)
          scans = from(s in "inbox_scans", where: s.recipient_id == ^owner, select: s.id)

          for table <- ~w(inbox_scan_actors inbox_scan_entries) do
            Repo.delete_all(from(row in table, where: row.scan_id in subquery(scans)),
              prefix: @prefix
            )
          end

          Repo.delete_all(from(r in "notice_reasons", where: r.notice_id in subquery(notices)),
            prefix: @prefix
          )

          for table <-
                ~w(inbox_scans inbox_revisions read_receipts message_members messages unread_summaries notice_facts) do
            Repo.delete_all(from(row in table, where: row.recipient_id == ^owner),
              prefix: @prefix
            )
          end
        end)
      end)
    end)

    event = %{
      recipient_id: owner,
      actor_id: actor,
      occurred_at: DateTime.utc_now(),
      source: {:follow, 1},
      scope: {:none, 0},
      proof: :confirmed
    }

    %{event: event, peer: peer}
  end

  test "并发首写、旧撤销与新增交错，重复演员只算一人", %{event: event, peer: peer} do
    owner = event.recipient_id
    second = %{event | source: {:follow, 2}}
    third = %{event | source: {:follow, 3}}
    fourth = %{event | source: {:follow, 4}, actor_id: peer}
    writes = race([event, event, second, third, fourth], &NotificationStore.create_batch([&1]))
    assert Enum.frequencies(writes) == %{{:ok, [:created]} => 4, {:ok, [:replayed]} => 1}

    Sandbox.unboxed_run(Repo, fn ->
      assert {:ok, [%{id: id, actor_count: 2}]} = NotificationStore.page(owner, 10)
      assert {:ok, :withdrawn} = NotificationStore.withdraw(%{event | proof: :withdrawn})
      assert {:ok, [%{id: ^id, actor_count: 2}]} = NotificationStore.page(owner, 10)
    end)

    fifth = %{event | source: {:follow, 5}, actor_id: peer}

    results =
      race([{:remove, second}, {:remove, third}, {:add, fifth}, {:remove, fifth}], fn
        {:remove, fact} -> NotificationStore.withdraw(%{fact | proof: :withdrawn})
        {:add, fact} -> NotificationStore.create_batch([fact])
      end)

    assert Enum.count(results, &(&1 == {:ok, :withdrawn})) == 3
    assert Enum.at(results, 2) in [{:ok, [:created]}, {:ok, [:withdrawn]}]

    Sandbox.unboxed_run(Repo, fn ->
      assert {:ok, [%{actor_count: 1}]} = NotificationStore.page(owner, 10)

      assert {:ok, [:withdrawn, :withdrawn, :withdrawn, :withdrawn]} =
               NotificationStore.create_batch([event, second, third, fifth])

      assert {:ok, :withdrawn} = NotificationStore.withdraw(%{fourth | proof: :withdrawn})
      assert {:ok, []} = NotificationStore.page(owner, 10)

      assert 0 ==
               Repo.one!(
                 from(s in "unread_summaries",
                   where: s.recipient_id == ^owner,
                   select: s.visible_unread_count
                 ),
                 prefix: @prefix
               )
    end)
  end

  test "四次跨日回复按全部 24 种顺序独立提交，重放不增加代次", %{event: event} do
    proof = %{role: :proven, authorized: true, revoked: false, inbox: {1, 1}, email: nil}
    times = [0, 13, 26, 39]

    orders =
      for a <- times,
          b <- times -- [a],
          c <- times -- [a, b],
          d <- times -- [a, b, c],
          do: [a, b, c, d]

    facts =
      for {order, scope} <- Enum.with_index(orders, 1), hour <- order do
        id = hour + 1

        %{
          event
          | scope: {:binding, scope},
            source: {:comment, id, :reply, 8, %{{:reply, "r#{id}"} => proof}},
            occurred_at: DateTime.add(event.occurred_at, hour, :hour)
        }
      end

    Sandbox.unboxed_run(Repo, fn ->
      for fact <- facts do
        assert {:ok, [:created]} = NotificationStore.create_batch([fact])
      end

      assert {:ok, rows} = NotificationStore.page(event.recipient_id, 100)
      assert length(rows) == 24
      latest = DateTime.add(event.occurred_at, 39, :hour)

      assert Enum.all?(
               rows,
               &(&1.actor_count == 1 and &1.unread and
                   DateTime.compare(&1.activity_at, latest) == :eq)
             )

      assert {:ok, replays} = NotificationStore.create_batch(Enum.reverse(facts))
      assert replays == List.duplicate(:replayed, 96)
      assert {:ok, ^rows} = NotificationStore.page(event.recipient_id, 100)
      assert {:ok, %{notification: 24}} = NotificationRead.summary(event.recipient_id)
    end)
  end

  test "同一发生并发到达只展示一次，旧阅读引用和新活动交错", %{event: event} do
    owner = event.recipient_id
    proof = %{role: :proven, authorized: true, revoked: false, inbox: {1, 1}, email: nil}

    reply = %{
      event
      | scope: {:binding, 1},
        source: {:comment, 1, :reply, 8, %{{:reply, "r1"} => proof}}
    }

    mention = %{
      reply
      | source:
          {:comment, 1, :reply, 8,
           %{{:reply, "r1"} => proof, {:mention, Ecto.UUID.generate()} => proof}}
    }

    calls = race([reply, mention], &NotificationStore.reconcile/1)
    assert Enum.at(calls, 1) == {:ok, :mention}
    assert hd(calls) in [{:ok, :notification}, {:error, :incomplete_evidence}]

    {group, ref} =
      Sandbox.unboxed_run(Repo, fn ->
        assert {:ok, [%{id: id}]} = NotificationStore.page(owner, 10, "mention")
        assert {:ok, []} = NotificationStore.page(owner, 10)
        assert {:ok, %{mention: 1, notification: 0}} = NotificationRead.summary(owner)
        assert {:ok, [:created]} = NotificationStore.create_batch([event])
        assert {:ok, [%{id: group}]} = NotificationStore.page(owner, 10)
        assert {:ok, reference} = NotificationRead.reference(owner, group, &access/1)
        refute id == group
        {group, reference}
      end)

    assert [{:ok, 1}, {:ok, [:created]}] =
             race([:confirm, :append], fn
               :confirm -> NotificationRead.confirm(owner, ref, &access/1)
               :append -> NotificationStore.create_batch([%{event | source: {:follow, 2}}])
             end)

    Sandbox.unboxed_run(Repo, fn ->
      assert {:ok, 0} = NotificationRead.confirm(owner, ref, &access/1)
      assert {:ok, %{mention: 1, notification: 1}} = NotificationRead.summary(owner)
      assert {:ok, rows} = NotificationStore.page(owner, 10)
      assert [%{id: unread_id}] = Enum.filter(rows, & &1.unread)

      if unread_id == group do
        assert length(rows) == 1
      else
        assert [%{id: ^group, unread: false}] = Enum.reject(rows, & &1.unread)
      end

      assert ["1", "2"] ==
               Repo.all(
                 from(m in "message_members",
                   join: fact in "notice_facts",
                   on: fact.id == m.notice_id,
                   where: m.recipient_id == ^owner and m.shape == "group" and m.active,
                   order_by: fact.occurrence_ref,
                   select: fact.occurrence_ref
                 ),
                 prefix: @prefix
               )
    end)
  end

  test "最后一份依据永久撤销与迟到确认并发，旧组不重开", %{event: event} do
    proof = %{role: :proven, authorized: true, revoked: false, inbox: {3, 3}, email: nil}

    fact = %{
      event
      | scope: {:binding, 1},
        source: {:comment, 1, :reply, 8, %{{:reply, "r1"} => proof}}
    }

    revoked = %{
      fact
      | source: {:comment, 1, :reply, 8, %{{:reply, "r1"} => %{proof | revoked: true}}}
    }

    owner = event.recipient_id

    original =
      Sandbox.unboxed_run(Repo, fn ->
        assert {:ok, [:created]} = NotificationStore.create_batch([fact])
        assert {:ok, [%{id: id}]} = NotificationStore.page(owner, 10)
        id
      end)

    results = race([revoked, fact, fact], &NotificationStore.reconcile/1)
    assert hd(results) == {:ok, :withdrawn}
    assert Enum.all?(results, &(&1 in [{:ok, :withdrawn}, {:ok, :notification}]))

    Sandbox.unboxed_run(Repo, fn ->
      assert {:ok, []} = NotificationStore.page(owner, 10)
      assert {:ok, %{notification: 0}} = NotificationRead.summary(owner)
      assert {:ok, :withdrawn} = NotificationStore.reconcile(fact)
      next = %{fact | source: {:comment, 2, :reply, 8, %{{:reply, "r2"} => proof}}}
      assert {:ok, [:created]} = NotificationStore.create_batch([next])
      assert {:ok, [%{id: id}]} = NotificationStore.page(owner, 10)
      refute id == original
      assert {:ok, %{notification: 1}} = NotificationRead.summary(owner)
    end)
  end

  test "撤权与标读并发时仅扣一次，失效引用不能重新确认", %{event: event} do
    owner = event.recipient_id

    ref =
      Sandbox.unboxed_run(Repo, fn ->
        assert {:ok, [:created]} = NotificationStore.create_batch([event])

        assert {:ok, %{entries: [%{id: id}], complete: true}} =
                 NotificationScan.page(owner, "notification", 1, 10, 500, nil, &access/1)

        assert {:ok, reference} = NotificationRead.reference(owner, id, &access/1)
        reference
      end)

    [confirmed, hidden] =
      race([:confirm, :hidden], fn
        :confirm -> NotificationRead.confirm(owner, ref, &access/1)
        :hidden -> NotificationStore.visibility(%{event | proof: :hidden})
      end)

    assert confirmed in [{:ok, 1}, {:error, :unavailable}]
    assert hidden == {:ok, :hidden}

    Sandbox.unboxed_run(Repo, fn ->
      assert {:ok, %{notification: 0}} = NotificationRead.summary(owner)
      assert {:error, :unavailable} = NotificationRead.confirm(owner, ref, &access/1)
      assert {:ok, :visible} = NotificationStore.visibility(%{event | proof: :visible})

      assert {:error, :unavailable} =
               NotificationRead.confirm(owner, ref, fn ids -> {:ok, 2, MapSet.new(ids)} end)

      assert {:ok, %{notification: count}} = NotificationRead.summary(owner)
      assert count == if(confirmed == {:ok, 1}, do: 0, else: 1)
    end)
  end

  test "相同操作并发续读与清理串行，未过期的工作不被后台删除", %{event: event} do
    owner = event.recipient_id
    operation = Ecto.UUID.generate()

    Sandbox.unboxed_run(Repo, fn ->
      for batch <- Enum.chunk_every(1..501, 100) do
        facts =
          for id <- batch do
            %{
              event
              | scope: {:binding, 101},
                source: {:upvote, to_string(id), :article, article_uuid(id)}
            }
          end

        assert {:ok, _} = NotificationStore.create_batch(facts)
      end

      assert {:ok, %{continuation: cursor}} =
               NotificationScan.page(owner, "notification", 1, 10, 500, nil, &access/1)

      assert {:ok, %{entries: [_ | _]}} =
               NotificationScan.page(owner, "notification", 1, 10, 500, cursor, &access/1)

      assert {:ok, %{state: :pending, affected_count: 500}} =
               NotificationRead.all(owner, "notification", operation, &access/1)
    end)

    [first, second, cleanup] =
      race([:read, :read, :cleanup], fn
        :read -> NotificationRead.all(owner, "notification", operation, &access/1)
        :cleanup -> NotificationScan.cleanup(owner, "notification", 500)
      end)

    assert first == {:ok, 501}
    assert second == {:ok, 501}
    assert cleanup in [{:ok, :empty}, {:ok, 500}]

    Sandbox.unboxed_run(Repo, fn ->
      assert {:ok, %{notification: 0}} = NotificationRead.summary(owner)
      assert {:ok, 501} = NotificationRead.all(owner, "notification", operation, &access/1)
    end)
  end

  defp access(ids), do: {:ok, 1, MapSet.new(ids)}

  defp race(items, operation) do
    parent = self()

    tasks =
      Enum.map(items, fn item ->
        Task.async(fn ->
          Sandbox.unboxed_run(Repo, fn ->
            send(parent, {:ready, self()})

            receive do
              :go -> operation.(item)
            after
              5_000 -> raise "fixture barrier expired"
            end
          end)
        end)
      end)

    for task <- tasks do
      assert_receive {:ready, pid} when pid == task.pid, 5_000
    end

    Enum.each(tasks, &send(&1.pid, :go))
    Task.await_many(tasks, 15_000)
  end
end
