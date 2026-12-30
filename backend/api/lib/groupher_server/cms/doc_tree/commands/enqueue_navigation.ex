defmodule GroupherServer.CMS.DocTree.Commands.EnqueueNavigation do
  @moduledoc """
  显式选择尚未公开的 Pin 和 Link，只更新当前集合的目录队列。

      选定集合与节点 -> 校验队列写权限 -> 锁定队列并核对版本 -> 返回新队列版本
  """

  use GroupherServer.CommandPipeline,
    adapter: GroupherServer.CMS.CommandPipelineAdapter

  alias GroupherServer.{Accounts, CMS}
  alias Accounts.Model.User
  alias CMS.DocTree.Commands.EnqueueNavigationConfirmation, as: Confirmation
  alias CMS.DocTree.{Commands.CollectionTarget, Publish.Queue, WorkspaceUpdate}
  alias CMS.Model.Community

  @pipeline operation: :doc_enqueue_navigation,
            confirmation: Confirmation,
            target: :community,
            params: [:collection_id, :tree_revision, :queue_revision, :node_ids]
  receipt_pipeline run_receipt(
                     community,
                     collection_id,
                     tree_revision,
                     queue_revision,
                     node_ids,
                     actor,
                     command_id
                   ) do
    prepare(fn -> CollectionTarget.prepare(community, collection_id) end)

    gate(fn candidate -> CMS.Gate.check_in_transaction(actor, :docs_queue_write, candidate) end)

    change(fn canonical, operation_ref ->
      with {:ok, canonical} <- CollectionTarget.restore(community, canonical),
           {:ok, queue} <- Queue.lock_or_create(canonical) do
        WorkspaceUpdate.enqueue_navigation(
          canonical,
          queue,
          tree_revision,
          queue_revision,
          node_ids,
          actor,
          operation_ref
        )
      end
    end)

    confirm(fn result ->
      {:ok,
       %Confirmation{
         data: %{
           "community_id" => community.id,
           "collection_id" => collection_id,
           "queue_revision" => result.queue.queue_revision
         }
       }}
    end)

    present(fn confirmation -> present_result(confirmation, community, actor) end)
  end

  @doc "在两个版本均匹配时一次入队所选导航，重放返回原队列版本。"
  def execute(
        %Community{} = community,
        tree_revision,
        queue_revision,
        ids,
        %User{} = actor,
        command_id
      )
      when is_integer(tree_revision) and tree_revision >= 0 and is_integer(queue_revision) and
             queue_revision >= 0 and is_list(ids) and ids != [] and is_binary(command_id) do
    if Enum.all?(ids, &(is_binary(&1) and byte_size(&1) in 1..80)) and
         length(ids) == length(Enum.uniq(ids)) do
      run_receipt(
        community,
        community.docs_collection_id,
        tree_revision,
        queue_revision,
        Enum.sort(ids),
        actor,
        command_id
      )
    else
      {:error, :invalid_tree_input}
    end
  end

  def execute(_, _, _, _, _, _), do: {:error, :invalid_tree_input}

  defp present_result(
         %Confirmation{
           data: %{"community_id" => id, "queue_revision" => revision}
         } = confirmation,
         %Community{id: id} = community,
         actor
       ) do
    with {:ok, community} <- CollectionTarget.replay(community, confirmation),
         {:ok, _} <- CMS.Gate.access_check(actor, :docs_queue_write, community) do
      {:ok, %{queue_revision: revision}}
    end
  end

  defp present_result(_, _, _), do: {:error, CMS.ErrorCat.command_result_unavailable()}
end
