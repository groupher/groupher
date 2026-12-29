defmodule GroupherServer.CMS.Comments.Commands.Update do
  @moduledoc """
  Updates Comment content inside its parent Article aggregate boundary.

      target Comment
        -> Gate authorization + aggregate transaction/lock
        -> parse body -> update canonical Comment -> sync embedded replies
        -> enqueue durable Comment effects -> commit
        -> enqueue best-effort mention reconciliation

  Solution identity is never inferred from a Comment flag. Read-side Query
  code derives it from `PostSolution`; the Comment row remains the body
  authority.
  """

  use GroupherServer.CommandPipeline,
    adapter: GroupherServer.CMS.CommandPipelineAdapter

  alias GroupherServer.{Accounts, CMS, ReviewBot}
  alias Accounts.Model.User
  alias CMS.{FrontDesk, Comments}
  alias CMS.Comments.Commands.CommentConfirmation, as: Confirmation
  alias CMS.Comments.{Effects, Mentions}
  alias Comments.Persist
  alias CMS.Model.{Comment, Community}
  alias Helper.{ORM, T}

  @type result :: %{comment: Comment.t(), article: struct(), command_id: String.t() | nil}

  @doc "Updates a Comment while binding retries to the supplied command id."
  @spec execute(Comment.t(), map(), non_neg_integer(), User.t(), String.t()) ::
          T.domain_res(result())
  def execute(%Comment{} = comment, body_bag, expected_version, %User{} = actor, command_id) do
    with {:ok, %Community{} = community} <- CMS.Comments.RequestCommunity.resolve(comment) do
      execute(comment, body_bag, expected_version, actor, command_id, community)
    end
  end

  @doc "Updates a Comment through the Community named by the public request path."
  def execute(
        %Comment{} = comment,
        body_bag,
        expected_version,
        %User{} = actor,
        command_id,
        %Community{} = community,
        annotation_notes \\ [],
        item_edits \\ []
      ) do
    execute_pipeline(
      comment,
      body_bag,
      expected_version,
      actor,
      command_id,
      community,
      annotation_notes,
      item_edits
    )
  end

  @pipeline operation: :comment_update,
            confirmation: Confirmation,
            target: :comment,
            params: [:body_bag, :expected_version, :annotation_notes, :item_edits]

  receipt_pipeline execute_pipeline(
                     comment,
                     body_bag,
                     expected_version,
                     actor,
                     command_id,
                     community,
                     annotation_notes,
                     item_edits
                   ) do
    gate(fn candidate ->
      CMS.Gate.check_comment_in_transaction(actor, :edit, candidate, community)
    end)

    change(fn {canonical, article}, operation_ref ->
      with {:ok, _} <-
             CMS.Widgets.ItemEdits.apply_changes(
               canonical,
               actor,
               community.id,
               command_id,
               item_edits
             ),
           {:ok, _} <-
             CMS.Widgets.Annotations.update_comment_notes(
               canonical,
               actor,
               community.id,
               annotation_notes
             ) do
        update_new(
          canonical,
          article,
          body_bag,
          expected_version,
          actor,
          command_id,
          community.id,
          operation_ref
        )
      end
    end)

    confirm(fn result -> {:ok, confirmation(result)} end)
    present(fn confirmation -> update_result(confirmation, comment.id, community, actor) end)
  end

  defp update_result(%Confirmation{data: data}, comment_id, community, actor) do
    update_result(%{command_id: data["command_id"]}, comment_id, community, actor)
  end

  defp update_result(receipt, comment_id, community, actor) do
    with {:ok, current} <- ORM.find(Comment, comment_id),
         {:ok, binding} <- FrontDesk.resolve_binding(current.article_id, community.id),
         {:ok, thread} <- FrontDesk.thread_of(current),
         {:ok, article} <-
           FrontDesk.article(
             %{
               community: community.slug,
               thread: thread,
               inner_id: binding.inner_id
             },
             actor
           ),
         {:ok, loaded} <- Persist.preload_full_body(current) do
      {:ok,
       %{
         comment: loaded,
         article: article,
         command_id: receipt.command_id
       }}
    end
  end

  defp update_new(
         canonical,
         article,
         body_bag,
         expected_version,
         actor,
         command_id,
         community_id,
         operation_ref
       ) do
    CMS.Comments.Summary.with_change(canonical, operation_ref, fn ->
      update_content_new(
        canonical,
        article,
        body_bag,
        expected_version,
        actor,
        command_id,
        community_id,
        operation_ref
      )
    end)
  end

  defp update_content_new(
         canonical,
         article,
         body_bag,
         expected_version,
         actor,
         command_id,
         community_id,
         operation_ref
       ) do
    with {:ok, lifecycle} <- Comments.Lifecycle.lock(canonical.id),
         {:ok, updated} <- Persist.update_content(canonical, body_bag, expected_version),
         {:ok, prepared} <- Mentions.update(updated, operation_ref, community_id),
         {:ok, _review} <-
           register_comment_review(
             updated,
             lifecycle,
             community_id,
             operation_ref,
             prepared.review
           ),
         mode = Comments.NoticeFact.capture_mode(updated, :direct),
         {:ok, captured} <- CMS.Mentions.capture_in_transaction(prepared.selection, mode),
         {:ok, removed} <- Comments.NoticeFact.refresh_origin_in_transaction(updated, captured),
         {:ok, _} <-
           Comments.NoticeFact.register_in_transaction(
             updated,
             prepared.selection,
             operation_ref,
             :edit
           ),
         {:ok, _} <-
           Comments.NoticeFact.recheck_in_transaction(
             updated,
             operation_ref,
             captured.removed ++ removed
           ),
         {:ok, _} <-
           enqueue_comment_effects(updated, actor, command_id, community_id, operation_ref),
         {:ok, _} <-
           CMS.SearchArtiments.SourceJoint.comment(article, updated, operation_ref, :edit) do
      {:ok, %{comment: updated, article: article, command_id: command_id}}
    end
  end

  defp register_comment_review(
         %Comment{} = comment,
         lifecycle,
         community_id,
         operation_ref,
         evidence
       ) do
    with {:ok, configs} <- ReviewBot.configs_for_target(community_id, :comment) do
      content = %{title: "", body: evidence.plain_text, images: evidence.images}

      target = %{
        type: :comment,
        comment_id: comment.id,
        lifecycle: lifecycle,
        operation_ref: operation_ref
      }

      CMS.Review.RequestSubmission.register_in_transaction(target, content, configs, :edit)
    end
  end

  defp confirmation(%{comment: comment, article: article, command_id: command_id}) do
    %Confirmation{
      data: %{
        "comment_id" => to_string(comment.id),
        "article_id" => to_string(article.id),
        "command_id" => command_id
      }
    }
  end

  defp enqueue_comment_effects(
         %Comment{} = comment,
         %User{} = actor,
         _command_id,
         community_id,
         operation_ref
       ) do
    case Effects.updated(comment, actor, community_id, operation_ref) do
      {:ok, _event} -> {:ok, :pass}
      {:error, reason} -> {:error, reason}
    end
  end
end
