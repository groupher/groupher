defmodule GroupherServer.Messaging.DirectPreferences do
  @moduledoc """
  直接提及的站内渠道证明。来源事务冻结原设置，读取时只接受同一连续启用区间。
  CMS 负责原发生、提及实例及终止，当前资源权限由调用者另行核验。
  """

  alias GroupherServer.CMS.Model.{Mentions.Receipt, PostPublication}

  @doc "按已确认的原 P1 与 R 构造冻结值，缺失设置保留未知。"
  def freeze(%PostPublication{} = fact, %Receipt{} = receipt, preference) do
    with true <- same_source?(fact, receipt),
         {:ok, original} <- preference_for(receipt.recipient_id, preference) do
      {:ok, %{identity: identity(receipt), original: original}}
    else
      false -> {:error, :inconsistent_direct_source}
      {:error, _} = error -> error
    end
  end

  @doc "只对原凭据裁决渠道。关闭、代次中断或 R 终止均不可恢复。"
  def evaluate(%Receipt{} = receipt, proof, current) do
    with {:ok, preference} <- preference_for(receipt.recipient_id, current) do
      cond do
        proof && proof.identity != identity(receipt) ->
          {:error, :inconsistent_direct_source}

        receipt.revoked_at || receipt.withdrawn_at ->
          {:ok, :terminated}

        is_nil(proof) || is_nil(proof.original) ->
          {:ok, :pending}

        not proof.original.enabled ->
          {:ok, :terminated}

        is_nil(preference) ->
          {:ok, :pending}

        preference.generation < proof.original.generation ->
          {:error, :inconsistent_direct_preference}

        not preference.enabled or preference.generation != proof.original.generation ->
          {:ok, :terminated}

        preference.operation_ref != proof.original.operation_ref ->
          {:error, :inconsistent_direct_preference}

        true ->
          {:ok, {:enabled, {proof.original.generation, preference.generation}}}
      end
    end
  end

  defp same_source?(fact, receipt) do
    receipt.scope_type == :binding and receipt.source_type == :post and
      receipt.occurrence_type == :publication and receipt.occurrence_ref == fact.occurrence_ref and
      receipt.scope_ref == fact.scope_ref and receipt.source_ref == fact.target_ref and
      receipt.selection_ref == fact.selection_ref and receipt.occurred_at == fact.occurred_at and
      receipt.recipient_id != fact.author_id
  end

  defp identity(receipt) do
    Map.take(receipt, [:recipient_id, :instance_id, :scope_ref, :occurrence_ref])
  end

  defp preference_for(_, nil), do: {:ok, nil}

  defp preference_for(id, %{
         recipient_id: id,
         enabled: enabled,
         generation: generation,
         operation_ref: operation
       })
       when is_boolean(enabled) and is_integer(generation) and generation > 0 do
    case Ecto.UUID.cast(operation) do
      {:ok, ^operation} ->
        {:ok, %{enabled: enabled, generation: generation, operation_ref: operation}}

      _ ->
        {:error, :inconsistent_direct_preference}
    end
  end

  defp preference_for(_, _), do: {:error, :inconsistent_direct_preference}
end
