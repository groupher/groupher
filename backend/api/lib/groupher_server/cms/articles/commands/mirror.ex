defmodule GroupherServer.CMS.Articles.Commands.Mirror do
  @moduledoc """
  Adds one ordinary Article binding without changing the stable Article identity.

      CMS.Articles.mirror -> CMS.Command -> Gate -> BindingPersist -> binding result
  """

  use GroupherServer.CommandPipeline,
    adapter: GroupherServer.CMS.CommandPipelineAdapter

  alias GroupherServer.{Accounts, CMS}
  alias Accounts.Model.User
  alias CMS.Articles.{BindingPersist, BindingReview, Bindings.Tags}
  alias CMS.Articles.Commands.{BindingConfirmation, BindingSupport}

  @doc "Executes or replays one authorized mirror command."
  def execute(destination, article_id, tag_ids, %User{} = actor, source, command_id) do
    with {:ok, article} <- BindingSupport.load_article(article_id),
         {:ok, :supported} <- BindingSupport.ensure_ordinary(article) do
      execute_pipeline(
        article,
        source,
        source.id,
        destination,
        destination.id,
        tag_ids,
        actor,
        command_id
      )
    end
  end

  @pipeline operation: :article_mirror,
            confirmation: BindingConfirmation,
            target: :article,
            params: [:source_community_id, :destination_community_id, :tag_ids]

  receipt_pipeline execute_pipeline(
                     article,
                     source,
                     source_community_id,
                     destination,
                     destination_community_id,
                     tag_ids,
                     actor,
                     command_id
                   ) do
    gate(fn candidate ->
      with {:ok, :pass} <-
             CMS.Articles.MutationLock.admit(
               [candidate.id],
               [source.id, destination.id],
               :binding_write
             ) do
        CMS.Gate.check_in_transaction(actor, :mirror, candidate, source)
      end
    end)

    change(fn canonical, operation_ref ->
      with {:ok, binding} <- BindingPersist.mirror(canonical, destination, operation_ref),
           {:ok, binding} <- Tags.replace(binding, tag_ids),
           {:ok, :pass} <-
             BindingReview.register_binding_review(canonical, destination, operation_ref),
           {:ok, _} <-
             BindingSupport.invalidate_scope(
               destination,
               binding,
               canonical.thread,
               operation_ref
             ),
           {:ok, _destination} <-
             CMS.Communities.update_count_field(destination, canonical.thread),
           {:ok, _} <- CMS.SearchArtiments.SourceJoint.binding(canonical, operation_ref) do
        {:ok, canonical}
      end
    end)

    confirm(fn canonical ->
      {:ok, BindingSupport.confirmation(canonical, destination, command_id)}
    end)

    present(fn confirmation -> BindingSupport.present_article({:ok, confirmation}) end)
  end
end
