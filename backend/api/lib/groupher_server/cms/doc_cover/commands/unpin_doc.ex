defmodule GroupherServer.CMS.DocCover.Commands.UnpinDoc do
  @moduledoc """
  Removes one pinned Doc page under Gate admission.

      GraphQL mutation
        -> concrete DocCover command
        -> CMS.Gate
        -> DocCover.Persist
  """
  use GroupherServer.CommandPipeline,
    adapter: GroupherServer.CMS.CommandPipelineAdapter

  alias GroupherServer.CMS
  alias CMS.DocCover.{Commands.ConfirmationSupport, Commands.DocCoverConfirmation, Persist}
  alias CMS.DocTree.Commands.CollectionTarget
  alias CMS.Model.Community

  @doc """
  Executes the unpin command.

  ## Examples

      UnpinDoc.execute(community, node_id, actor, command_id)
      #=> {:ok, pinned_doc}
  """
  @spec execute(Community.t(), term(), term(), Ecto.UUID.t()) :: term()
  def execute(community, node_id, actor, command_id) do
    run_receipt(community, community.docs_collection_id, node_id, actor, command_id)
  end

  @pipeline operation: :doc_cover_unpin_doc,
            confirmation: DocCoverConfirmation,
            target: :community,
            params: [:collection_id, :node_id]
  receipt_pipeline run_receipt(community, collection_id, node_id, actor, command_id) do
    prepare(fn -> CollectionTarget.prepare(community, collection_id) end)
    gate(fn candidate -> CMS.Gate.check_in_transaction(actor, :manage_docs, candidate) end)

    change(fn canonical, operation_ref ->
      with {:ok, canonical} <- CollectionTarget.restore(community, canonical) do
        CMS.DocTree.Publication.Presentation.write(canonical, operation_ref, fn ->
          Persist.unpin_doc(canonical, node_id)
        end)
      end
    end)

    confirm(fn result ->
      {:ok, ConfirmationSupport.confirmation(result, command_id, community)}
    end)

    present(fn confirmation ->
      with {:ok, canonical} <- CMS.Gate.access_check(actor, :manage_docs, community),
           target = %{canonical | docs_collection_id: collection_id},
           {:ok, _} <- CollectionTarget.replay(target, confirmation) do
        ConfirmationSupport.present({:ok, confirmation})
      end
    end)
  end
end
