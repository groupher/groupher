defmodule GroupherServer.Test.Monitor.API.PersistTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.Monitor
  alias Monitor.API.{Persist, Model.Request}

  defp reservation do
    %{
      request_id: Ecto.UUID.generate(),
      credential_id: 9001,
      community_ids: [1001],
      occurred_at: DateTime.utc_now(:second)
    }
  end

  test "预留身份核对两次 SQL，首次补写一次 SQL，重放补写两次 SQL" do
    owner = self()
    handler = {__MODULE__, make_ref()}

    :telemetry.attach(
      handler,
      [:groupher_server, :repo, :query],
      fn _, timing, metadata, _ ->
        if self() == owner and metadata.source == "api_requests" do
          send(owner, {:api_sql, timing.total_time})
        end
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler) end)
    attrs = reservation()
    assert {:ok, :pass} = Persist.reserve(attrs)
    assert_receive {:api_sql, _}
    assert_receive {:api_sql, _}
    refute_receive {:api_sql, _}, 0
    complete = Map.merge(attrs, %{status: 200, duration_ms: 342})
    assert {:ok, :pass} = Persist.complete(complete)
    assert_receive {:api_sql, _}
    refute_receive {:api_sql, _}, 0
    assert {:ok, :pass} = Persist.complete(complete)
    assert_receive {:api_sql, _}
    assert_receive {:api_sql, _}
    refute_receive {:api_sql, _}, 0
  end

  test "相同预留幂等，另一凭据和另一授权集合不能消费同一身份" do
    attrs = reservation()
    assert {:ok, :pass} = Persist.reserve(attrs)
    assert {:ok, :pass} = Persist.reserve(attrs)
    assert {:error, :api_usage_not_recorded} = Persist.reserve(%{attrs | credential_id: 9002})
    assert {:error, :api_usage_not_recorded} = Persist.reserve(%{attrs | community_ids: [1002]})
    assert Repo.get_by!(Request, request_id: attrs.request_id).credential_id == 9001
  end

  test "完成首次结果保留，缺失预留与凭据冲突不能返回成功" do
    attrs = reservation()
    complete = Map.merge(attrs, %{status: 200, duration_ms: 342, community_id: nil})
    assert {:error, :api_request_reservation_missing} = Persist.complete(complete)
    assert {:ok, :pass} = Persist.reserve(attrs)

    assert {:error, :api_request_scope_mismatch} =
             Persist.complete(%{complete | credential_id: 9002})

    assert {:ok, :pass} = Persist.complete(complete)
    assert {:ok, :pass} = Persist.complete(%{complete | status: 500, duration_ms: 999})
    assert %{status: 200, duration_ms: 342} = Repo.get_by!(Request, request_id: attrs.request_id)
  end

  test "独立失败信号不含凭据或请求内容" do
    owner = self()
    handler = {__MODULE__, make_ref()}

    :telemetry.attach(
      handler,
      [:groupher, :monitor, :collection],
      fn _, measures, metadata, _ ->
        send(owner, {:failure, measures, metadata})
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler) end)
    assert {:error, :api_request_not_recorded} = Persist.complete(%{request_id: "missing"})
    assert_receive {:failure, %{count: 1}, %{reason: :api_request_not_recorded} = metadata}
    assert Enum.sort(Map.keys(metadata)) == [:environment, :reason, :result, :source]
  end

  test "无效完成结果不消耗首次完成机会，零毫秒有效" do
    attrs = reservation()
    assert {:ok, :pass} = Persist.reserve(attrs)
    complete = Map.merge(attrs, %{status: 200, duration_ms: 0})

    for invalid <- [
          %{complete | duration_ms: -1},
          %{complete | status: nil},
          %{complete | duration_ms: 2_147_483_648}
        ] do
      assert {:error, :api_request_not_recorded} = Persist.complete(invalid)
    end

    assert %{status: nil, duration_ms: nil} = Repo.get_by!(Request, request_id: attrs.request_id)
    assert {:ok, :pass} = Persist.complete(complete)
    assert %{status: 200, duration_ms: 0} = Repo.get_by!(Request, request_id: attrs.request_id)
  end

  test "预留不能携带完成值，首次完成时间不可被调用方或重放覆盖" do
    attrs =
      Map.merge(reservation(), %{
        status: 200,
        duration_ms: 5,
        completed_at: ~U[2001-01-01 00:00:00Z]
      })

    assert {:ok, :pass} = Persist.reserve(attrs)
    assert %{status: nil, completed_at: nil} = Repo.get_by!(Request, request_id: attrs.request_id)
    assert {:ok, :pass} = Persist.complete(attrs)
    first = Repo.get_by!(Request, request_id: attrs.request_id)
    assert DateTime.after?(first.completed_at, ~U[2001-01-01 00:00:00Z])
    assert first.execution_status == nil
    assert {:ok, :pass} = Persist.complete(%{attrs | status: 500})
    assert Repo.get_by!(Request, request_id: attrs.request_id).completed_at == first.completed_at
  end

  test "未完成计量与当前 UTC 月内计量不随监控清理删除" do
    now = DateTime.utc_now(:second)
    pending = %{reservation() | occurred_at: DateTime.add(now, -60, :day)}
    recent = reservation()
    assert {:ok, :pass} = Persist.reserve(pending)
    assert {:ok, :pass} = Persist.reserve(recent)
    assert {:ok, :pass} = Persist.complete(Map.merge(recent, %{status: 200, duration_ms: 1}))
    assert {:ok, _} = Persist.prune(DateTime.add(now, 1, :day), 100)
    assert Repo.get_by!(Request, request_id: pending.request_id).status == nil
    assert Repo.get_by!(Request, request_id: recent.request_id).status == 200
  end

  test "执行前绑定的真实目标不能被另一范围的完成覆盖" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    {:ok, other} = mock_community(owner)
    attrs = reservation()
    assert {:ok, :pass} = Persist.reserve(attrs)
    bound = Map.put(attrs, :community_id, community.id)
    assert {:ok, :bound} = Persist.target(bound)
    conflicting = Map.merge(attrs, %{community_id: other.id, status: 200, duration_ms: 1})
    assert {:error, :api_request_scope_mismatch} = Persist.complete(conflicting)
    assert %{status: nil, community_id: id} = Repo.get_by!(Request, request_id: attrs.request_id)
    assert id == community.id
    assert {:ok, :pass} = Persist.complete(Map.merge(bound, %{status: 200, duration_ms: 1}))
    assert {:error, :api_request_scope_mismatch} = Persist.complete(conflicting)
    assert Repo.get_by!(Request, request_id: attrs.request_id).community_id == community.id
  end

  test "两个独立数据库连接并发完成同一预留，只保留一套首次结果" do
    Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
      attrs = reservation()
      assert {:ok, :pass} = Persist.reserve(attrs)

      try do
        tasks =
          for {status, duration} <- [{200, 342}, {503, 999}] do
            Task.async(fn ->
              :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo, sandbox: false)

              try do
                receive do
                  :start -> :ok
                end

                Persist.complete(Map.merge(attrs, %{status: status, duration_ms: duration}))
              after
                Ecto.Adapters.SQL.Sandbox.checkin(Repo)
              end
            end)
          end

        Enum.each(tasks, &send(&1.pid, :start))
        assert Enum.map(tasks, &Task.await/1) == [{:ok, :pass}, {:ok, :pass}]
        row = Repo.get_by!(Request, request_id: attrs.request_id)
        assert {row.status, row.duration_ms} in [{200, 342}, {503, 999}]
        assert %DateTime{} = row.completed_at
      after
        Repo.delete_all(from(r in Request, where: r.request_id == ^attrs.request_id))
      end
    end)
  end
end
