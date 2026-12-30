defmodule GroupherServer.CMS.DocTree.Commands.ReleaseQueue do
  @moduledoc """
  Releases a site's complete Docs Queue under Gate and Command Receipt.

    The GraphQL entry requires the target schema; remaining publication effects
    must be switched before deploying the new contract.

      Docs release command -> Gate / Receipt -> QueueRelease -> Public and Release
  """

  use GroupherServer.CommandPipeline,
    adapter: GroupherServer.CMS.CommandPipelineAdapter

  alias GroupherServer.{Accounts, CMS, Repo}
  alias Accounts.Model.User
  alias CMS.DocTree.Commands.CollectionTarget
  alias CMS.DocTree.Commands.ReleaseQueueConfirmation, as: Confirmation
  alias CMS.DocTree.Publish.{Queue, QueueRelease}
  alias CMS.Model.{Community, DocsRelease}

  @pipeline operation: :doc_release_queue,
            confirmation: Confirmation,
            target: :community,
            params: [:collection_id, :revision, :impact_token]
  receipt_pipeline run_receipt(
                     community,
                     collection_id,
                     revision,
                     actor,
                     command_id,
                     impact_token
                   ) do
    prepare(fn -> CollectionTarget.prepare(community, collection_id) end)

    gate(fn candidate -> CMS.Gate.check_in_transaction(actor, :docs_queue_publish, candidate) end)

    change(fn canonical, operation_ref ->
      with {:ok, canonical} <- CollectionTarget.restore(community, canonical),
           {:ok, queue} <- Queue.lock_or_create(canonical) do
        QueueRelease.run(
          canonical,
          queue,
          revision,
          actor,
          command_id,
          operation_ref,
          impact_token
        )
      end
    end)

    confirm(fn result ->
      {:ok,
       %Confirmation{
         data: %{
           "community_id" => community.id,
           "collection_id" => collection_id,
           "release_id" => result.release.id,
           "queue_revision" => result.queue.queue_revision
         }
       }}
    end)

    present(fn confirmation -> present_result(confirmation, community, actor) end)
  end

  @doc "Publishes the approved Queue revision through an idempotent command receipt."
  def execute(community, revision, actor, command_id, impact_token \\ nil)

  def execute(%Community{} = community, revision, %User{} = actor, command_id, impact_token)
      when is_integer(revision) and revision >= 0 and is_binary(command_id) and
             (is_nil(impact_token) or is_binary(impact_token)) do
    run_receipt(
      community,
      community.docs_collection_id,
      revision,
      actor,
      command_id,
      impact_token
    )
  end

  def execute(_, _, _, _, _), do: {:error, :invalid_docs_publish}

  defp present_result(
         %Confirmation{
           data: %{"community_id" => id, "release_id" => release_id} = data
         } = confirmation,
         %Community{id: id} = community,
         actor
       ) do
    with {:ok, community} <- CollectionTarget.replay(community, confirmation),
         {:ok, _} <- CMS.Gate.access_check(actor, :docs_queue_publish, community),
         %DocsRelease{sealed: true} <-
           Repo.get_by(DocsRelease,
             id: release_id,
             community_id: id,
             collection_id: community.docs_collection_id
           ) do
      {:ok, %{release_id: release_id, queue_revision: data["queue_revision"]}}
    else
      _ -> {:error, CMS.ErrorCat.command_result_unavailable()}
    end
  end

  defp present_result(_, _, _), do: {:error, CMS.ErrorCat.command_result_unavailable()}
end
