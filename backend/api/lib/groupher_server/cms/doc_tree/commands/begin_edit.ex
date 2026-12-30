defmodule GroupherServer.CMS.DocTree.Commands.BeginEdit do
  @moduledoc """
  Explicitly starts editing a public Doc, creating its default copy only if absent.

      BeginEdit -> Gate / Receipt -> site / Article locks -> current Public -> D identity
  """
  use GroupherServer.CommandPipeline, adapter: GroupherServer.CMS.CommandPipelineAdapter
  alias GroupherServer.{Accounts, CMS}
  alias Accounts.Model.User
  alias CMS.DocTree.Commands.{BeginEditConfirmation, CollectionTarget}
  alias CMS.DocTree.{DefaultCopy, Publish.SiteLock}
  alias CMS.Model.Community

  @pipeline operation: :docs_begin_edit,
            confirmation: BeginEditConfirmation,
            target: :community,
            params: [:collection_id, :article_id, :public_snapshot_id]
  receipt_pipeline run_receipt(
                     community,
                     collection_id,
                     article_id,
                     public_snapshot_id,
                     actor,
                     command_id
                   ) do
    prepare(fn -> CollectionTarget.prepare(community, collection_id) end)

    gate(fn candidate ->
      with {:ok, :acquired} <- SiteLock.acquire(candidate),
           {:ok, article} <-
             CMS.Gate.check_in_transaction(
               actor,
               :edit_article,
               %{id: article_id, thread: :doc},
               candidate
             ) do
        CollectionTarget.restore(candidate, article.community)
      end
    end)

    change(fn canonical, _operation_ref ->
      with {:ok, state} <- DefaultCopy.load(canonical, article_id),
           true <- state.lifecycle.state == :published do
        DefaultCopy.ensure(canonical, article_id, public_snapshot_id, actor)
      else
        false -> {:error, :invalid_doc_lifecycle}
        {:error, _} = error -> error
      end
    end)

    confirm(fn work ->
      {:ok,
       %BeginEditConfirmation{
         data: %{
           "community_id" => community.id,
           "collection_id" => collection_id,
           "article_id" => article_id,
           "working_copy_id" => work.id,
           "revision" => work.revision
         }
       }}
    end)

    present(fn confirmation ->
      with {:ok, community} <- CollectionTarget.replay(community, confirmation),
           {:ok, _} <-
             CMS.Gate.access_check(actor, :edit_article, %{
               id: article_id,
               thread: :doc,
               community: community
             }) do
        {:ok,
         %{
           working_copy_id: confirmation.data["working_copy_id"],
           revision: confirmation.data["revision"]
         }}
      end
    end)
  end

  @doc "Creates or returns D for an explicitly selected current public Snapshot."
  def execute(%Community{} = community, article_id, snapshot_id, %User{} = actor, command_id)
      when is_binary(article_id) and is_binary(snapshot_id) and is_binary(command_id) do
    run_receipt(
      community,
      community.docs_collection_id,
      article_id,
      snapshot_id,
      actor,
      command_id
    )
  end

  def execute(_, _, _, _, _), do: {:error, :invalid_doc_identity}
end
