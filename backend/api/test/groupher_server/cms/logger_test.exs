defmodule GroupherServer.Test.CMS.LoggerTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{CMS, Repo}
  alias CMS.Logger.Model.Event

  test "事务外写入使用普通语句，约束错误返回 changeset" do
    Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
      assert {:error, %Ecto.Changeset{}} =
               CMS.logger_record(%{
                 community_id: -1,
                 component: "command",
                 event: "command.failed",
                 level: "error",
                 outcome: "rolled_back"
               })
    end)
  end

  test "同秒事件分页按完整排序键继续，日统计与原始条数一致" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    time = DateTime.utc_now() |> DateTime.add(-60, :second) |> DateTime.truncate(:second)

    for _ <- 1..51 do
      {:ok, _} =
        CMS.logger_record(%{
          community_id: community.id,
          occurred_at: time,
          component: "command",
          event: "command.completed",
          level: "info",
          outcome: "committed"
        })
    end

    {:ok, scope} = CMS.build_community_passport_scope(owner, community)
    {:ok, first} = CMS.logger_read(community, owner, :list, %{}, scope)
    {:ok, second} = CMS.logger_read(community, owner, :list, %{cursor: first.end_cursor}, scope)
    assert length(first.entries) == 50
    assert length(second.entries) == 1
    assert length(Enum.uniq_by(first.entries ++ second.entries, & &1.event_id)) == 51
    {:ok, buckets} = CMS.logger_read(community, owner, :stats, %{}, scope)
    assert Enum.sum(Enum.map(buckets, & &1.info)) == 51
  end

  test "多人合批时用户与 Ticket 必须匹配同一输入" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)

    {:ok, event} =
      CMS.logger_record(%{
        community_id: community.id,
        component: "ticket_projection",
        event: "projection.completed",
        level: "info",
        outcome: "committed"
      })

    t7 = Ecto.UUID.generate()
    t8 = Ecto.UUID.generate()

    for {key, ticket, change} <- [{"alice", t7, 1}, {"bob", t8, 2}] do
      Repo.insert!(%CMS.Logger.Model.Input{
        community_id: community.id,
        event_id: event.event_id,
        initiator_key: key,
        ticket_id: ticket,
        change_id: change
      })
    end

    assert [matched] =
             Repo.all(
               CMS.Logger.Query.scoped(community.id, %{initiator_key: "alice", ticket_id: t7})
             )

    assert matched.event_id == event.event_id

    assert [] ==
             Repo.all(
               CMS.Logger.Query.scoped(community.id, %{initiator_key: "alice", ticket_id: t8})
             )
  end

  test "事务回滚撤销成功事件，随后保留无 operation_ref 的失败事件" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    Logger.metadata(http_request_id: "receipt-test-request", community_id: community.id)
    on_exit(fn -> Logger.reset_metadata() end)
    command_id = Ecto.UUID.generate()
    key = Integer.to_string(owner.id)

    assert {:error, :forced} =
             Repo.transaction(fn ->
               {:ok, event} =
                 CMS.Logger.CommandEvents.record(
                   key,
                   command_id,
                   Ecto.UUID.generate(),
                   "committed"
                 )

               send(self(), {:rolled_back_event, event.event_id})
               Repo.rollback(:forced)
             end)

    assert_receive {:rolled_back_event, event_id}
    assert is_nil(Repo.get(Event, event_id))
    assert {:ok, failed} = CMS.Logger.CommandEvents.record(key, command_id, nil, "rolled_back")
    assert failed.command_id == command_id
    assert failed.initiator_key == key
    assert is_nil(failed.operation_ref)
  end

  test "同一事件重投保持原记录，清理只删除过期事件" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    old = DateTime.utc_now() |> DateTime.add(-40, :day) |> DateTime.truncate(:second)

    attrs = %{
      event_id: Ecto.UUID.generate(),
      community_id: community.id,
      occurred_at: old,
      component: "command",
      event: "command.failed",
      level: "error",
      outcome: "rolled_back",
      initiator_key: Integer.to_string(owner.id),
      command_id: Ecto.UUID.generate()
    }

    assert {:ok, first} = CMS.logger_record(attrs)
    assert {:ok, duplicate} = CMS.logger_record(attrs)
    assert first == duplicate
    assert is_nil(first.operation_ref)

    current = %{
      attrs
      | event_id: Ecto.UUID.generate(),
        occurred_at: DateTime.utc_now() |> DateTime.truncate(:second)
    }

    assert {:ok, retained} = CMS.logger_record(current)
    cutoff = DateTime.utc_now() |> DateTime.add(-30, :day)
    assert {:ok, %{events: _count, audits: _audits}} = CMS.logger_prune(cutoff, 1000)
    assert is_nil(Repo.get(Event, first.event_id))
    assert Repo.get(Event, retained.event_id)
  end
end
