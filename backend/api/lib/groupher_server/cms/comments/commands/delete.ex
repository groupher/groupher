defmodule GroupherServer.CMS.Comments.Commands.Delete do
  @moduledoc """
  Soft-deletes a Comment and reconciles the current Post solution atomically.

      target Comment
        -> Gate authorization + parent aggregate transaction/lock
        -> if current solution: revoke binding + solution Activity
        -> remove independent pin -> transition Lifecycle -> tombstone body
        -> commit -> enqueue search metrics projection

  A future physical hard-destroy command remains a separate operation; its
  foreign-key cascade semantics are not simulated here.
  """

  use GroupherServer.CommandPipeline,
    adapter: GroupherServer.CMS.CommandPipelineAdapter

  alias GroupherServer.{Accounts, CMS}

  alias Accounts.Model.User
  alias CMS.FrontDesk

  alias CMS.Comments.{
    Lifecycle,
    ErrorCat,
    Persist,
    ResourceSolution,
    ResourceSubscription,
    Solution
  }

  alias CMS.Comments.Commands.CommentConfirmation, as: Confirmation
  alias CMS.Comments.Effects
  alias CMS.Model.{Article, Comment, Community, PinnedComment}

  alias Helper.{ORM, T}

  @delete_hint Comment.delete_hint()

  @type result :: %{comment: Comment.t(), article: struct(), command_id: String.t()}

  @doc "Deletes a Comment while binding retries to the supplied command id."
  @spec execute(Comment.t(), User.t(), String.t()) :: T.domain_res(result())
  def execute(%Comment{} = comment, %User{} = actor, command_id) do
    with {:ok, %Community{} = community} <- CMS.Comments.RequestCommunity.resolve(comment) do
      execute(comment, actor, command_id, community)
    end
  end

  @doc "Deletes a Comment through the Community named by the public request path."
  def execute(%Comment{} = comment, %User{} = actor, command_id, %Community{} = community) do
    execute_pipeline(comment, actor, command_id, community)
  end

  @pipeline operation: :comment_delete,
            confirmation: Confirmation,
            target: :comment,
            params: []

  receipt_pipeline execute_pipeline(comment, actor, command_id, community) do
    gate(fn candidate ->
      with {:ok, _} <- prepare_resource(candidate, community) do
        CMS.Gate.check_comment_in_transaction(actor, :delete, candidate, community)
      end
    end)

    change(fn {canonical, article}, operation_ref ->
      with {:ok, result} <- delete_new(canonical, article, actor, command_id, operation_ref),
           {:ok, _} <-
             ResourceSolution.capture(
               article,
               canonical,
               actor,
               community,
               operation_ref,
               :deletion
             ) do
        {:ok, result}
      end
    end)

    confirm(fn result -> {:ok, confirmation(result)} end)
    present(fn confirmation -> delete_result(confirmation, comment.id, community, actor) end)
  end

  @pipeline operation: :comment_restore,
            confirmation: Confirmation,
            target: :comment,
            params: []

  receipt_pipeline restore(comment, actor, command_id, community) do
    gate(fn candidate ->
      CMS.Gate.check_comment_in_transaction(actor, :restore, candidate, community)
    end)

    change(fn {canonical, article}, operation_ref ->
      with {:ok, restored} <- Persist.restore_deleted(canonical, operation_ref),
           {:ok, _} <- Effects.updated(restored, actor, community.id, operation_ref) do
        {:ok, %{comment: restored, article: article, command_id: command_id}}
      end
    end)

    confirm(fn result -> {:ok, confirmation(result)} end)
    present(fn confirmation -> delete_result(confirmation, comment.id, community, actor) end)
  end

  defp prepare_resource(%Comment{thread: :post} = comment, community) do
    ResourceSubscription.prepare(comment.article_id, community.id)
  end

  defp prepare_resource(_, _), do: {:ok, :outside}

  defp delete_result(%Confirmation{data: data}, comment_id, community, actor) do
    delete_result(%{command_id: data["command_id"]}, comment_id, community, actor)
  end

  defp delete_result(receipt, comment_id, community, actor) do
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
           ) do
      {:ok,
       %{
         comment: GroupherServer.Repo.preload(current, :body),
         article: article,
         command_id: receipt.command_id
       }}
    end
  end

  defp delete_new(%Comment{} = comment, article, actor, command_id, operation_ref) do
    occurred_at = DateTime.utc_now(:second)

    with {:ok, _} <- ensure_not_archived(comment) do
      delete_new(comment, actor, article, command_id, operation_ref, occurred_at)
    end
  end

  defp delete_new(comment, actor, article, command_id, operation_ref, occurred_at) do
    CMS.Comments.Summary.with_change(comment, operation_ref, fn ->
      delete_facts(comment, actor, article, command_id, operation_ref, occurred_at)
    end)
  end

  defp delete_facts(comment, actor, article, command_id, operation_ref, occurred_at) do
    with {:ok, _} <- revoke_if_current(article, comment, actor, operation_ref, occurred_at),
         {:ok, _} <- ORM.findby_delete(PinnedComment, %{comment_id: comment.id}),
         {:ok, :pass} <-
           CMS.Review.Requests.mark_content_changed_in_transaction(%{
             type: :comment,
             comment_id: comment.id
           }),
         {:ok, :pass} <-
           GroupherServer.AlertWall.mark_target_deleted_in_transaction(
             :comment,
             to_string(comment.id),
             operation_ref
           ),
         {:ok, _} <- Lifecycle.transition(comment.id, :deleted, operation_ref),
         {:ok, :terminated} <- CMS.Interactions.terminate("comment", [comment.id]),
         {:ok, deleted} <- Persist.tombstone(comment, @delete_hint),
         {:ok, _} <- CMS.Mentions.remove_in_transaction({:comment, comment.id}),
         {:ok, _} <- CMS.Comments.NoticeFact.recheck_in_transaction(comment, operation_ref, :all),
         {:ok, _} <- record_article_metric(article, operation_ref, :comment_deleted),
         {:ok, _} <- enqueue_delete_effects(comment, article, actor, operation_ref),
         {:ok, _} <-
           CMS.SearchArtiments.SourceJoint.comment(article, comment, operation_ref, :delete) do
      {:ok, %{comment: deleted, article: article, command_id: command_id}}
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

  defp ensure_not_archived(comment) do
    if Map.get(comment, :is_archived) == true do
      {:error, ErrorCat.archived("comment is archived, can not be edit or delete")}
    else
      {:ok, :pass}
    end
  end

  defp revoke_if_current(
         %Article{thread: :post} = post,
         comment,
         actor,
         operation_ref,
         occurred_at
       ) do
    Solution.revoke_if_current(post, comment, actor, operation_ref, occurred_at)
  end

  defp revoke_if_current(_article, _comment, _actor, _operation_ref, _occurred_at) do
    {:ok, :unchanged}
  end

  defp record_article_metric(article, operation_id, metric) do
    case GroupherServer.Analysis.metric_event_append_article_action(article, operation_id, metric) do
      {:ok, _} -> {:ok, :pass}
      {:error, _reason} = error -> error
    end
  end

  defp enqueue_delete_effects(comment, article, _actor, operation_ref) do
    case Effects.deleted(comment, article, operation_ref) do
      {:ok, _event} -> {:ok, :pass}
      {:error, reason} -> {:error, reason}
    end
  end
end
