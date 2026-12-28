defmodule GroupherServer.CMS.Comments.Lifecycle do
  @moduledoc """
  Lifecycle authority for one Comment.

  Business position:

      CMS comment command
        -> Comment Lifecycle
        -> Repo / state transition
  """

  import Ecto.Query, warn: false

  alias GroupherServer.{CMS, Repo}

  alias CMS.Comments.ErrorCat
  alias CMS.ArtimentMentions.MentionsGraph.Revision, as: Revision
  alias CMS.Articles.MutationLock
  alias CMS.Model.{Comment, CommentLifecycle}
  alias CMS.ReviewBlocks

  @states [:visible, :deleted, :destroy]
  @allowed_transitions %{
    visible: [:visible, :deleted, :destroy],
    deleted: [:deleted, :visible, :destroy],
    destroy: [:destroy]
  }

  @doc """
  Returns the current lifecycle state for one comment.

  ## Examples

      CMS.Comments.Lifecycle.state(comment_id)

  """
  @spec state(integer()) ::
          {:ok, CommentLifecycle.state()} | {:error, ErrorCat.error()}
  def state(comment_id) do
    case Repo.get_by(CommentLifecycle, comment_id: comment_id) do
      %CommentLifecycle{state: state} -> {:ok, state}
      nil -> {:error, ErrorCat.lifecycle_not_found()}
    end
  end

  @doc """
  Creates the initial visible Lifecycle row for a newly inserted Comment.

  This primitive is called inside the owning Comment command transaction.

  ## Examples

      Comments.Lifecycle.ensure_created(comment.id)
  """
  @spec ensure_created(integer()) :: {:ok, CommentLifecycle.t()} | {:error, term()}
  def ensure_created(comment_id) when is_integer(comment_id) do
    %CommentLifecycle{}
    |> CommentLifecycle.changeset(%{
      comment_id: comment_id,
      state: :visible,
      version: 1,
      changed_at: DateTime.utc_now(:second)
    })
    |> Repo.insert()
  end

  @doc "Protects the parent and Comment before a visibility or moderation change."
  @spec admit_change(integer(), [integer()]) :: {:ok, :pass} | {:error, term()}
  def admit_change(comment_id, entry_ids \\ []) do
    parent = Repo.one(from(c in Comment, where: c.id == ^comment_id, select: c.article_id))

    with article_id when is_binary(article_id) <- parent,
         {:ok, :pass} <- MutationLock.admit([article_id], entry_ids, :shared) do
      MutationLock.lock_comment(comment_id, :exclusive)
    else
      nil -> {:error, ErrorCat.lifecycle_not_found()}
      {:error, _} = error -> error
    end
  end

  @doc """
  Locks the Lifecycle row for one canonical Comment in the caller transaction.

  ## Examples

      Comments.Lifecycle.lock(comment.id)
      #=> {:ok, %CommentLifecycle{}} | {:error, reason}
  """
  @spec lock(integer()) :: {:ok, CommentLifecycle.t()} | {:error, term()}
  def lock(comment_id) when is_integer(comment_id) do
    with true <- Repo.in_transaction?(),
         %CommentLifecycle{} = lifecycle <-
           Repo.one(
             from(lifecycle in CommentLifecycle,
               where: lifecycle.comment_id == ^comment_id,
               lock: "FOR UPDATE"
             )
           ) do
      {:ok, lifecycle}
    else
      false -> {:error, CMS.ErrorCat.review_transition_requires_transaction()}
      nil -> {:error, ErrorCat.lifecycle_not_found()}
    end
  end

  def lock(_comment_id), do: {:error, ErrorCat.lifecycle_not_found()}

  @doc """
  Locks and transitions an existing Comment Lifecycle row. When passed an
  already admitted and locked `CommentLifecycle` struct, it performs only the transition.

  This is a command-internal primitive, not a standalone delete or destroy
  business operation. Callers that change Comment visibility must reconcile
  parent aggregate bindings before invoking it.

  ## Examples

      Comments.Lifecycle.transition(comment.id, :deleted, operation_ref)
      Comments.Lifecycle.transition(locked_lifecycle, :deleted, operation_ref)
  """
  @spec transition(integer(), CommentLifecycle.state(), Ecto.UUID.t()) ::
          {:ok, CommentLifecycle.t()}
          | {:error, ErrorCat.error() | Ecto.Changeset.t()}
  def transition(comment_id, state, operation_ref)
      when is_integer(comment_id) and state in @states and is_binary(operation_ref) do
    Repo.transact(fn ->
      with {:ok, :pass} <- admit_change(comment_id),
           {:ok, lifecycle} <- lock(comment_id) do
        transition_with_summary(lifecycle, state, operation_ref)
      end
    end)
  end

  @spec transition(CommentLifecycle.t(), CommentLifecycle.state(), Ecto.UUID.t()) ::
          {:ok, CommentLifecycle.t()} | {:error, term()}
  def transition(%CommentLifecycle{state: :deleted}, :visible, _operation_ref) do
    {:error, ErrorCat.lifecycle_state_conflict()}
  end

  def transition(%CommentLifecycle{} = lifecycle, state, operation_ref)
      when state in @states and is_binary(operation_ref) do
    if Repo.in_transaction?() do
      transition_with_summary(lifecycle, state, operation_ref)
    else
      {:error, CMS.ErrorCat.review_transition_requires_transaction()}
    end
  end

  @doc "恢复已删除评论的生命周期状态，记录对应操作引用。"
  def restore(%CommentLifecycle{state: :deleted} = lifecycle, operation_ref) do
    if Repo.in_transaction?() do
      transition_with_summary(lifecycle, :visible, operation_ref)
    else
      {:error, CMS.ErrorCat.review_transition_requires_transaction()}
    end
  end

  defp transition_with_summary(lifecycle, state, operation_ref) do
    CMS.Comments.Summary.for_lifecycle(lifecycle, operation_ref, fn ->
      transition_fact(lifecycle, state)
    end)
  end

  defp transition_fact(%CommentLifecycle{state: state} = lifecycle, state), do: {:ok, lifecycle}

  defp transition_fact(lifecycle, state) do
    if state in Map.fetch!(@allowed_transitions, lifecycle.state) do
      now = DateTime.utc_now(:second)

      with {:ok, updated} <-
             lifecycle
             |> CommentLifecycle.changeset(%{
               state: state,
               version: lifecycle.version + 1,
               changed_at: now,
               deleted_at: state_time(state, :deleted, now, lifecycle.deleted_at),
               destroyed_at: state_time(state, :destroy, now, lifecycle.destroyed_at)
             })
             |> Repo.update(),
           {:ok, :pass} <- ReviewBlocks.recompute(updated),
           {:ok, :pass} <- Revision.bump() do
        {:ok, updated}
      end
    else
      {:error, ErrorCat.lifecycle_state_conflict()}
    end
  end

  @doc """
  Applies one scope-specific review restriction inside the caller's locked Comment transaction.

  ## Examples

      Comments.Lifecycle.apply_review_block(locked_lifecycle, attrs)
  """
  @spec apply_review_block(CommentLifecycle.t(), map()) ::
          {:ok, struct()} | {:error, term()}
  def apply_review_block(%CommentLifecycle{} = lifecycle, attrs) do
    CMS.Review.Restrictions.apply(lifecycle, attrs)
  end

  @doc """
  Ends the selected active restrictions for a Comment.

  ## Examples

      Comments.Lifecycle.end_review_blocks(lifecycle, scope_key, ids, operation_ref, reason)
  """
  @spec end_review_blocks(
          CommentLifecycle.t(),
          String.t(),
          [term()],
          Ecto.UUID.t(),
          String.t()
        ) ::
          {:ok, :pass} | {:error, term()}
  def end_review_blocks(
        %CommentLifecycle{} = lifecycle,
        scope_key,
        ids,
        operation_ref,
        reason
      ) do
    CMS.Review.Restrictions.end_blocks(lifecycle, scope_key, ids, operation_ref, reason)
  end

  defp state_time(:visible, :deleted, _, _), do: nil
  defp state_time(state, state, now, _current), do: now
  defp state_time(_state, _target, _now, current), do: current
end
