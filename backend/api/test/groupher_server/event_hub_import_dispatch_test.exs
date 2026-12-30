defmodule GroupherServer.EventHubImportDispatchTest do
  use ExUnit.Case, async: false

  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{CMS, EventHub, Repo}
  alias CMS.Import.Dispatch
  alias EventHub.{Model, Runner, WorkItems}

  @resource "https://import.groupher.com/internal/import/dispatch"
  @key {@resource, ["import:dispatch"]}
  @cache :groupher_service_token_cache

  setup do
    :ok = Sandbox.checkout(Repo)
    previous = Application.get_env(:groupher_server, Dispatch)
    previous_tokens = :ets.lookup(@cache, @key)

    Application.put_env(:groupher_server, Dispatch,
      origin: "https://import.example",
      plug: {Req.Test, __MODULE__}
    )

    :ets.insert(@cache, {@key, "test-service-token", System.system_time(:second) + 600})

    on_exit(fn ->
      :ets.delete(@cache, @key)
      :ets.insert(@cache, previous_tokens)

      if previous do
        Application.put_env(:groupher_server, Dispatch, previous)
      else
        Application.delete_env(:groupher_server, Dispatch)
      end
    end)

    payload = %{
      job_id: Ecto.UUID.generate(),
      phase: "analyze",
      attempt: 1,
      plan_revision: 0,
      unit_id: ""
    }

    %{payload: payload, registry: EventHub.registry!()}
  end

  test "登记随事务回滚，重放同一尝试只产生一个事件", %{payload: payload} do
    assert {:error, :rollback} =
             Repo.transact_result(fn ->
               assert {:ok, _} = Dispatch.publish(payload)
               {:error, :rollback}
             end)

    refute Repo.get_by(Model.Event, operation_ref: payload.job_id)
    assert {:ok, first} = Repo.transact_result(fn -> Dispatch.publish(payload) end)
    assert {:ok, second} = Repo.transact_result(fn -> Dispatch.publish(payload) end)
    assert first.id == second.id
    assert first.meta.operation_ref == payload.job_id
    assert first.meta.suboperation_ref == "import-#{payload.job_id}-analyze-1"

    assert Repo.get!(Model.Event, first.id).business_key ==
             Jason.encode!([payload.job_id, "analyze", 1, 0, ""])
  end

  test "冻结预览独立于执行事件，重放只提交原版本和任务键", %{payload: payload, registry: registry} do
    key = %{job_id: payload.job_id, plan_revision: 2}
    assert {:ok, first} = Repo.transact_result(fn -> Dispatch.preview(key) end)
    assert {:ok, second} = Repo.transact_result(fn -> Dispatch.preview(key) end)
    assert first.id == second.id
    assert first.meta.suboperation_ref == "import-#{key.job_id}-preview-2"

    Req.Test.expect(__MODULE__, fn conn ->
      refute Repo.in_transaction?()
      assert conn.request_path == "/internal/import/preview"
      assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer test-service-token"]
      assert {:ok, body, _} = Plug.Conn.read_body(conn)
      assert Jason.decode!(body) == %{"jobId" => key.job_id, "planRevision" => 2}

      Req.Test.json(conn, %{
        jobId: key.job_id,
        planRevision: 2,
        planDigest: String.duplicate("a", 64)
      })
    end)

    work = handoff(registry, first)
    assert {:ok, [%{status: :completed}]} = consume(registry, work)
  end

  test "拒绝夹带凭据及不完整的单元键", %{payload: payload} do
    for invalid <- [
          Map.put(payload, :credential, "secret"),
          %{payload | attempt: 0},
          %{payload | phase: "apply"},
          %{payload | phase: "apply", plan_revision: 1},
          %{payload | phase: "apply", unit_id: Ecto.UUID.generate()},
          %{payload | plan_revision: 1},
          %{payload | unit_id: Ecto.UUID.generate()}
        ] do
      assert {:error, :import_input_invalid} =
               Repo.transact_result(fn -> Dispatch.publish(invalid) end)
    end

    refute Repo.get_by(Model.Event, operation_ref: payload.job_id)
  end

  test "丢响应后按原键重投，收到正确实例才确认", %{payload: payload, registry: registry} do
    {:ok, event} = Repo.transact_result(fn -> Dispatch.publish(payload) end)
    instance = event.meta.suboperation_ref
    expected = %{"jobId" => payload.job_id, "phase" => "analyze", "attempt" => 1}

    Req.Test.expect(__MODULE__, fn conn ->
      assert_request(conn, expected)
      Req.Test.transport_error(conn, :timeout)
    end)

    Req.Test.expect(__MODULE__, fn conn ->
      assert_request(conn, expected)
      Req.Test.json(conn, %{"instanceId" => instance})
    end)

    work = handoff(registry, event)
    assert {:ok, [%{status: :pending}]} = consume(registry, work)

    Repo.update!(
      Ecto.Changeset.change(Repo.get!(Model.WorkItem, work.id),
        available_at: DateTime.add(DateTime.utc_now(:second), -1)
      )
    )

    assert {:ok, [%{status: :completed}]} = consume(registry, work)
    assert {:error, :not_claimable} = WorkItems.claim(work.id)
  end

  test "单元键包含计划和单元，错误实例不得确认", %{payload: payload, registry: registry} do
    unit = Ecto.UUID.generate()
    payload = %{payload | phase: "apply", unit_id: unit, plan_revision: 2}
    {:ok, event} = Repo.transact_result(fn -> Dispatch.publish(payload) end)
    assert event.meta.suboperation_ref == "import-#{payload.job_id}-apply-1-2-#{unit}"

    Req.Test.expect(__MODULE__, fn conn ->
      assert_request(conn, %{
        "jobId" => payload.job_id,
        "phase" => "apply",
        "attempt" => 1,
        "unitId" => unit,
        "planRevision" => 2
      })

      Req.Test.json(conn, %{"instanceId" => "other"})
    end)

    work = handoff(registry, event)
    assert {:ok, [%{status: :pending}]} = consume(registry, work)
  end

  test "旧代次收到成功响应也不能确认重新领取的工作", %{payload: payload, registry: registry} do
    {:ok, event} = Repo.transact_result(fn -> Dispatch.publish(payload) end)
    work = handoff(registry, event)

    Req.Test.expect(__MODULE__, fn conn ->
      claimed = Repo.get!(Model.WorkItem, work.id)
      expired = DateTime.add(DateTime.utc_now(:second), -1)
      Repo.update!(Ecto.Changeset.change(claimed, lease_until: expired))
      assert {:ok, next} = WorkItems.claim(work.id)
      assert next.claim_generation == claimed.claim_generation + 1
      Req.Test.json(conn, %{"instanceId" => event.meta.suboperation_ref})
    end)

    assert {:error, :stale_claim} = consume(registry, work)
    assert Repo.get!(Model.WorkItem, work.id).status == :claimed
  end

  defp handoff(registry, event) do
    assert {:ok, _} = EventHub.handoff(registry, event.id, %{})
    assert Repo.get!(Model.Event, event.id).dispatch_status == :dispatched
    Repo.get_by!(Model.WorkItem, event_id: event.id, listener_key: "doc_import_dispatch")
  end

  defp consume(registry, work) do
    assert {:ok, claim} = WorkItems.claim(work.id)
    assert claim.event_id == work.event_id
    Runner.run(registry, :doc_import_dispatch, [claim])
  end

  defp assert_request(conn, expected) do
    refute Repo.in_transaction?()
    assert conn.method == "POST"
    assert conn.request_path == "/internal/import/dispatch"
    assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer test-service-token"]
    assert {:ok, body, _} = Plug.Conn.read_body(conn)
    assert Jason.decode!(body) == expected
  end
end
