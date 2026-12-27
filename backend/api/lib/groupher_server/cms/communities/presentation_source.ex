defmodule GroupherServer.CMS.Communities.PresentationSource do
  @moduledoc """
  保存已交接的社区展示变更，不公开供应商地址或标签配置。

      社区变更 -> 原缓存失效行与任务 -> 保存交接事实
  """

  use GroupherServer.EventHub

  alias GroupherServer.{CMS, EventHub, PublicCache}
  alias CMS.Model.Community
  alias EventHub.Meta

  event(:community_presentation_registered,
    required: [:community_id, :operation_ref, :invalidation_ref],
    identity: [:community_id, :operation_ref],
    compare: [:invalidation_ref],
    validator: :valid?,
    require_suboperation: true,
    retention: :retain
  )

  @doc "在原事务交接、核验和登记同一份缓存失效。"
  def register(registry, %Community{} = community, operation_ref) do
    target = %{id: community.id, community: community.slug}

    with {:ok, invalidation} <-
           PublicCache.handoff(:community_presentation_changed, target, operation_ref),
         {:ok, :registered} <-
           PublicCache.verify_handoff(:community_presentation_changed, target, operation_ref),
         payload = %{
           community_id: community.id,
           operation_ref: operation_ref,
           invalidation_ref: invalidation.id
         },
         meta = %Meta{
           operation_ref: operation_ref,
           occurred_at: invalidation.inserted_at,
           suboperation_ref: to_string(community.id)
         },
         {:ok, _} <-
           EventHub.persist(registry, :community_presentation_registered, 1, payload, meta) do
      {:ok, invalidation}
    end
  end

  @doc "核对社区、原操作和原失效行身份。"
  def valid?(data) do
    is_integer(data.community_id) and data.community_id > 0 and
      Enum.all?([data.operation_ref, data.invalidation_ref], &(Ecto.UUID.cast(&1) == {:ok, &1}))
  end
end
