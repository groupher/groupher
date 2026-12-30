defmodule GroupherServer.CMS.Docs.Commands.SetDefaultCollection do
  @moduledoc """
  设置社区默认文档集合，在同一事务内登记缓存失效并保存回执。

      Gate -> SetDefaultCollection -> default pointer / Outbox
  """
  use GroupherServer.CommandPipeline, adapter: GroupherServer.CMS.CommandPipelineAdapter

  alias GroupherServer.{Accounts, CMS}
  alias Accounts.Model.User
  alias CMS.Docs.Collections
  alias CMS.Docs.Commands.{CollectionResult, SetDefaultCollectionConfirmation}
  alias CMS.Model.Community

  @pipeline operation: :docs_set_default_collection,
            confirmation: SetDefaultCollectionConfirmation,
            target: :community,
            params: [:collection_id]
  receipt_pipeline run_receipt(community, collection_id, actor, command_id) do
    gate(fn candidate ->
      CMS.Gate.check_in_transaction(actor, :docs_queue_configure, candidate)
    end)

    change(fn canonical, operation_ref ->
      with {:ok, selected} <- Collections.set_default(canonical, collection_id),
           {:ok, :pass} <- CMS.DocTree.Effects.enqueue_invalidation(canonical, operation_ref) do
        {:ok, selected}
      end
    end)

    confirm(fn selected ->
      {:ok,
       %SetDefaultCollectionConfirmation{
         data: %{"community_id" => selected.id, "collection_id" => selected.docs_collection_id}
       }}
    end)

    present(fn confirmation -> CollectionResult.present(confirmation, community, actor) end)
  end

  @doc "设置社区默认文档集合并返回经授权的集合。"
  def execute(%Community{} = community, collection_id, %User{} = actor, command_id)
      when is_binary(collection_id) and is_binary(command_id) do
    run_receipt(community, collection_id, actor, command_id)
  end

  def execute(_, _, _, _), do: {:error, :invalid_docs_collection}
end
