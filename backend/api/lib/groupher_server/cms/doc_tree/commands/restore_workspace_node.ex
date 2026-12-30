defmodule GroupherServer.CMS.DocTree.Commands.RestoreWorkspaceNode do
  @moduledoc """
  Restores one complete Docs Trash action under site Gate and Receipt.

      Docs restore command -> Gate / Receipt -> WorkspaceRestore -> working tree and Queue
  """
  use GroupherServer.CommandPipeline, adapter: GroupherServer.CMS.CommandPipelineAdapter
  alias GroupherServer.{Accounts, CMS, Repo}
  alias Accounts.Model.User
  alias CMS.DocTree.Commands.{CollectionTarget, TrashTarget}
  alias CMS.DocTree.Commands.RestoreWorkspaceNodeConfirmation, as: Confirmation
  alias CMS.DocTree.{Publish.Queue, WorkspaceRestore}
  alias CMS.Model.{Community, DocsTreeNode}

  @pipeline operation: :docs_restore_workspace_node,
            confirmation: Confirmation,
            target: :community,
            params: [
              :collection_id,
              :tree_revision,
              :queue_revision,
              :action_id,
              :record_revision,
              :target_parent,
              :target_index
            ]
  receipt_pipeline run_receipt(
                     community,
                     collection_id,
                     tree_revision,
                     queue_revision,
                     action_id,
                     record_revision,
                     target_parent,
                     target_index,
                     actor,
                     command_id
                   ) do
    prepare(fn -> CollectionTarget.prepare(community, collection_id) end)

    gate(fn candidate -> CMS.Gate.check_in_transaction(actor, :manage_docs, candidate) end)

    change(fn canonical, operation_ref ->
      with {:ok, canonical} <- CollectionTarget.restore(community, canonical),
           {:ok, queue} <- Queue.lock_or_create(canonical),
           {:ok, :pass} <-
             CMS.DocTree.CommunityTrashQuery.validate_revision(
               canonical,
               action_id,
               record_revision,
               queue
             ),
           {:ok, :pass} <- TrashTarget.check(canonical, action_id) do
        WorkspaceRestore.run(
          canonical,
          queue,
          tree_revision,
          queue_revision,
          action_id,
          target_parent,
          target_index,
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
           "node_id" => result.node_id,
           "tree_revision" => result.tree_revision,
           "queue_revision" => result.queue_revision
         }
       }}
    end)

    present(fn confirmation -> present_result(confirmation, community, actor) end)
  end

  @doc "Restores a Trash action once with expected workspace and Queue versions."
  def execute(
        %Community{} = community,
        tree_revision,
        queue_revision,
        action_id,
        record_revision,
        target_parent,
        target_index,
        %User{} = actor,
        command_id
      )
      when is_integer(tree_revision) and tree_revision >= 0 and is_integer(queue_revision) and
             queue_revision >= 0 and is_binary(action_id) and is_binary(record_revision) and
             is_binary(command_id) and
             (is_nil(target_parent) or is_binary(target_parent) or
                target_parent == :restore_original) and
             (is_nil(target_index) or (is_integer(target_index) and target_index >= 0)) and
             (target_parent != :restore_original or is_nil(target_index)) do
    run_receipt(
      community,
      community.docs_collection_id,
      tree_revision,
      queue_revision,
      action_id,
      record_revision,
      target_parent,
      target_index,
      actor,
      command_id
    )
  end

  def execute(_, _, _, _, _, _, _, _, _), do: {:error, :invalid_tree_input}

  defp present_result(
         %Confirmation{data: %{"community_id" => id} = data} = confirmation,
         %Community{id: id} = community,
         actor
       ) do
    with {:ok, community} <- CollectionTarget.replay(community, confirmation),
         {:ok, _} <- CMS.Gate.access_check(actor, :manage_docs, community),
         %DocsTreeNode{} <-
           Repo.get_by(DocsTreeNode,
             community_id: id,
             collection_id: community.docs_collection_id,
             stage: :draft,
             node_id: data["node_id"]
           ) do
      {:ok,
       %{
         node_id: data["node_id"],
         tree_revision: data["tree_revision"],
         queue_revision: data["queue_revision"]
       }}
    else
      _ -> {:error, CMS.ErrorCat.command_result_unavailable()}
    end
  end

  defp present_result(_, _, _), do: {:error, CMS.ErrorCat.command_result_unavailable()}
end
