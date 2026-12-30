defmodule GroupherServer.CMS.DocCover.Commands.ReorderPinnedDocs do
  @moduledoc """
  Reorders the complete pinned-doc collection under Gate admission.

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
  Executes the pinned-doc order command.

  ## Examples

      ReorderPinnedDocs.execute(community, node_ids, actor, command_id)
      #=> {:ok, %{done: true}}
  """
  @spec execute(Community.t(), list(), term(), Ecto.UUID.t()) :: term()
  def execute(community, ids, actor, command_id) do
    run_receipt(community, community.docs_collection_id, ids, actor, command_id)
  end

  @pipeline operation: :doc_cover_reorder_pinned_docs,
            confirmation: DocCoverConfirmation,
            target: :community,
            params: [:collection_id, :ids]

  receipt_pipeline run_receipt(community, collection_id, ids, actor, command_id) do
    prepare(fn -> CollectionTarget.prepare(community, collection_id) end)
    gate(fn candidate -> CMS.Gate.check_in_transaction(actor, :manage_docs, candidate) end)

    change(fn canonical, operation_ref ->
      with {:ok, canonical} <- CollectionTarget.restore(community, canonical) do
        CMS.DocTree.Publication.Presentation.write(canonical, operation_ref, fn ->
          Persist.reorder_pinned_docs(canonical, ids)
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
