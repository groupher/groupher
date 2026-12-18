defmodule GroupherServer.Test.Observer.API.PersistTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.Observer.API.{Persist, Model.Request}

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
      [:groupher, :api, :collection, :failure],
      fn _, measures, metadata, _ ->
        send(owner, {:failure, measures, metadata})
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler) end)
    assert {:error, :api_request_not_recorded} = Persist.complete(%{request_id: "missing"})
    assert_receive {:failure, %{count: 1}, %{reason: :api_request_not_recorded} = metadata}
    assert Map.keys(metadata) == [:reason]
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
end
