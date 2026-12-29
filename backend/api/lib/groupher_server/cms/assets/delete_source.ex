defmodule GroupherServer.CMS.Assets.DeleteSource do
  @moduledoc """
  登记社区资产删除及已经核实的定向交接。原对象、意图和任务在删除事务内同时提交。

      Asset receipt -> 定向原任务 -> 删除事实
  """

  use GroupherServer.EventHub
  alias GroupherServer.{CMS, EventHub}
  alias CMS.Assets.Effects
  alias CMS.Model.CommunityAsset
  alias EventHub.Meta

  @fields [:operation_ref, :community_id, :outbox_ref]

  event(:community_asset_deleted,
    required: [:asset_id | @fields],
    identity: [:asset_id],
    compare: @fields,
    validator: :valid?,
    require_suboperation: true,
    retention: :retain
  )

  @doc "按固定启动范围选择同一删除操作的唯一工作登记路径。"
  def register(
        %CommunityAsset{status: :deleted, storage: "r2", deleted_at: %DateTime{}} = asset,
        operation_ref
      ) do
    case EventHub.live_registry(:asset_delete) do
      {:ok, registry} -> capture(registry, asset, operation_ref)
      {:error, :event_hub_disabled} -> Effects.enqueue_provider_delete(asset, operation_ref)
      {:error, _} = error -> error
    end
  end

  def register(%CommunityAsset{} = asset, operation_ref) do
    Effects.enqueue_provider_delete(asset, operation_ref)
  end

  @doc "校验已软删除资产与原定向意图的最小事实。"
  def valid?(data) do
    Enum.all?([data.asset_id, data.community_id], &(is_integer(&1) and &1 > 0)) and
      Enum.all?([data.operation_ref, data.outbox_ref], &(Ecto.UUID.cast(&1) == {:ok, &1}))
  end

  defp capture(registry, asset, operation_ref) do
    with {:ok, outbox} <- Effects.handoff(asset, operation_ref),
         payload = %{
           asset_id: asset.id,
           community_id: asset.community_id,
           outbox_ref: outbox.id,
           operation_ref: operation_ref
         },
         meta = %Meta{
           operation_ref: operation_ref,
           occurred_at: asset.deleted_at,
           suboperation_ref: to_string(asset.id)
         },
         {:ok, _} <- EventHub.persist(registry, :community_asset_deleted, 1, payload, meta) do
      {:ok, outbox}
    end
  end
end
