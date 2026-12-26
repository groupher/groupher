defmodule GroupherServer.EventHubRecoveryTest do
  use ExUnit.Case, async: false

  import Ecto.Query

  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{EventHub, Repo}
  alias EventHub.Model.Recovery

  setup do
    :ok = Sandbox.checkout(Repo)

    attrs = %{
      operation_ref: Ecto.UUID.generate(),
      work_type: :work_item,
      work_id: Ecto.UUID.generate(),
      failure_generation: 3,
      listener_key: "notices",
      actor_type: :platform,
      actor_ref: "user/12",
      reason_code: "manual_retry",
      previous_error_code: "exhausted",
      previous_attempts: 8,
      previous_claim_generation: 11
    }

    %{attrs: attrs}
  end

  defp insert(attrs) do
    %Recovery{}
    |> Ecto.Changeset.change(attrs)
    |> Ecto.Changeset.unique_constraint(:operation_ref)
    |> Ecto.Changeset.unique_constraint(:work_id, name: :event_hub_recoveries_failure_index)
    |> Ecto.Changeset.check_constraint(:work_type, name: :event_hub_recoveries_identity_check)
    |> Ecto.Changeset.check_constraint(:actor_type, name: :event_hub_recoveries_audit_check)
    |> Repo.insert(mode: :savepoint)
  end

  test "操作 UUID 及失败身份分别唯一，允许同工作的新失败代次", %{attrs: attrs} do
    assert {:ok, first} = insert(attrs)
    assert {:error, conflict} = insert(%{attrs | work_id: Ecto.UUID.generate()})
    assert Keyword.has_key?(conflict.errors, :operation_ref)
    assert {:error, duplicate} = insert(%{attrs | operation_ref: Ecto.UUID.generate()})
    assert Keyword.has_key?(duplicate.errors, :work_id)

    next = %{attrs | operation_ref: Ecto.UUID.generate(), failure_generation: 4}
    assert {:ok, _} = insert(next)
    assert {:ok, _} = insert(%{attrs | operation_ref: Ecto.UUID.generate(), work_type: :progress})
    assert Repo.aggregate(from(r in Recovery, where: r.work_id == ^first.work_id), :count) == 3
    assert Repo.get!(Recovery, first.id).previous_claim_generation == 11
  end

  test "来源与执行工作保留不同身份，拒绝缺代次、空审计和非规范原因", %{attrs: attrs} do
    event = %{attrs | work_type: :event, listener_key: nil, previous_claim_generation: nil}
    assert {:ok, _} = insert(event)

    for invalid <- [
          %{attrs | failure_generation: 0},
          %{attrs | previous_attempts: -1},
          %{attrs | previous_claim_generation: nil},
          %{attrs | listener_key: nil},
          %{event | listener_key: "notices"},
          %{event | previous_claim_generation: 1}
        ] do
      assert {:error, changeset} = insert(%{invalid | operation_ref: Ecto.UUID.generate()})
      assert Keyword.has_key?(changeset.errors, :work_type)
    end

    for invalid <- [
          %{attrs | actor_ref: " "},
          %{attrs | reason_code: "retry\n"},
          %{attrs | previous_error_code: "invalid error"}
        ] do
      assert {:error, changeset} = insert(%{invalid | operation_ref: Ecto.UUID.generate()})
      assert Keyword.has_key?(changeset.errors, :actor_type)
    end
  end
end
