defmodule GroupherServer.Test.Messaging.DirectPreferencesTest do
  use ExUnit.Case, async: true

  alias GroupherServer.{CMS, Messaging}
  alias CMS.Model.{Mentions.Receipt, PostPublication}
  alias Messaging.DirectPreferences

  setup do
    fact = %PostPublication{
      target_ref: Ecto.UUID.generate(),
      scope_ref: 27,
      selection_ref: Ecto.UUID.generate(),
      occurrence_ref: Ecto.UUID.generate(),
      occurred_at: DateTime.utc_now(:second),
      author_id: 18
    }

    receipt = %Receipt{
      instance_id: Ecto.UUID.generate(),
      recipient_id: 23,
      scope_type: :binding,
      source_type: :post,
      occurrence_type: :publication,
      source_ref: fact.target_ref,
      scope_ref: fact.scope_ref,
      occurrence_ref: fact.occurrence_ref,
      selection_ref: fact.selection_ref,
      occurred_at: fact.occurred_at
    }

    preference = %{
      recipient_id: receipt.recipient_id,
      enabled: true,
      generation: 9,
      operation_ref: Ecto.UUID.generate()
    }

    %{fact: fact, receipt: receipt, preference: preference}
  end

  test "同一原依据重放稳定，关闭重开不补发", f do
    assert {:ok, proof} = DirectPreferences.freeze(f.fact, f.receipt, f.preference)
    assert {:ok, ^proof} = DirectPreferences.freeze(f.fact, f.receipt, f.preference)
    assert {:ok, {:enabled, {9, 9}}} = DirectPreferences.evaluate(f.receipt, proof, f.preference)
    closed = %{f.preference | enabled: false, generation: 10, operation_ref: Ecto.UUID.generate()}
    reopened = %{closed | enabled: true, generation: 11, operation_ref: Ecto.UUID.generate()}
    assert {:ok, :terminated} = DirectPreferences.evaluate(f.receipt, proof, closed)
    assert {:ok, :terminated} = DirectPreferences.evaluate(f.receipt, proof, reopened)
    assert {:ok, disabled} = DirectPreferences.freeze(f.fact, f.receipt, closed)
    assert {:ok, :terminated} = DirectPreferences.evaluate(f.receipt, disabled, reopened)
  end

  test "缺证不追认，撤销优先于缺证", f do
    assert {:ok, proof} = DirectPreferences.freeze(f.fact, f.receipt, nil)
    assert {:ok, :pending} = DirectPreferences.evaluate(f.receipt, proof, f.preference)
    assert {:ok, :pending} = DirectPreferences.evaluate(f.receipt, nil, f.preference)

    for key <- [:revoked_at, :withdrawn_at] do
      ended = Map.put(f.receipt, key, f.fact.occurred_at)
      assert {:ok, :terminated} = DirectPreferences.evaluate(ended, proof, nil)
    end
  end

  test "拒绝跨范围、收件人及同代不同操作", f do
    assert {:ok, proof} = DirectPreferences.freeze(f.fact, f.receipt, f.preference)

    assert {:error, :inconsistent_direct_source} =
             DirectPreferences.freeze(f.fact, %{f.receipt | scope_ref: 30}, f.preference)

    assert {:error, :inconsistent_direct_source} =
             DirectPreferences.evaluate(
               %{f.receipt | instance_id: Ecto.UUID.generate()},
               proof,
               f.preference
             )

    assert {:error, :inconsistent_direct_preference} =
             DirectPreferences.evaluate(f.receipt, proof, %{f.preference | recipient_id: 24})

    assert {:error, :inconsistent_direct_preference} =
             DirectPreferences.evaluate(f.receipt, proof, %{
               f.preference
               | operation_ref: Ecto.UUID.generate()
             })
  end
end
