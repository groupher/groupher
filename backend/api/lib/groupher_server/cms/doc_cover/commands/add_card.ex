defmodule GroupherServer.CMS.DocCover.Commands.AddCard do
  @moduledoc """
  Adds one published Group to the docs cover under Gate admission.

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
  Executes the add-card command; `command_id` is the caller's identity.

  ## Examples

      AddCard.execute(community, group_node_id, actor, command_id)
      #=> {:ok, cover_card}
  """
  @spec execute(Community.t(), term(), term(), Ecto.UUID.t()) :: term()
  def execute(community, group_node_id, actor, command_id) do
    run_receipt(community, community.docs_collection_id, group_node_id, actor, command_id)
  end

  @pipeline operation: :doc_cover_add_card,
            confirmation: DocCoverConfirmation,
            target: :community,
            params: [:collection_id, :group_node_id]
  receipt_pipeline run_receipt(community, collection_id, group_node_id, actor, command_id) do
    prepare(fn -> CollectionTarget.prepare(community, collection_id) end)
    gate(fn candidate -> CMS.Gate.check_in_transaction(actor, :manage_docs, candidate) end)

    change(fn canonical, operation_ref ->
      with {:ok, canonical} <- CollectionTarget.restore(community, canonical) do
        CMS.DocTree.Publication.Presentation.write(canonical, operation_ref, fn ->
          Persist.add_card(canonical, group_node_id)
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
