defmodule GroupherServer.CMS.Comments do
  @moduledoc """
  Public CMS boundary for Comment reads, aggregate commands and independent states.

  Business position:

      GraphQL resolver / internal caller
        -> CMS.Comments
             -> Store / Query          -> batched response projection
             -> Commands.<Action>      -> canonical aggregate transaction
             -> Persist / States owners
  """

  alias __MODULE__.{
    CommandResult,
    InteractionResponse,
    Query
  }

  alias __MODULE__.Query.Reconcile, as: Reconcile

  alias __MODULE__.Commands.{
    Create,
    Delete,
    StateChange,
    Update
  }

  alias __MODULE__.Solution
  alias GroupherServer.{Accounts, Analysis, CMS}

  alias Accounts.Model.User

  alias CMS.FrontDesk
  alias CMS.Model.{Comment, Community}
  alias Helper.T

  @doc """
  Fetches one persisted Comment by id.

  ## Examples

      CMS.Comments.fetch_comment(comment_id)
  """
  @spec fetch_comment(T.id()) :: T.domain_res(Comment.t())
  def fetch_comment(comment_id), do: Reconcile.fetch_comment(comment_id)

  @doc """
  Fetches one Comment together with its full Article-facing information.

  ## Examples

      CMS.Comments.fetch_full_comment(comment_id)
  """
  @spec fetch_full_comment(T.id()) :: T.domain_res(T.article_info())
  def fetch_full_comment(comment_id), do: Reconcile.fetch_full_comment(comment_id)

  @doc "Assembles the interaction fields for a Comment already resolved by FrontDesk."
  @spec comment_view(Comment.t(), User.t() | nil) :: T.domain_res(Comment.t())
  def comment_view(%Comment{} = comment, viewer \\ nil) do
    InteractionResponse.one(comment, viewer)
  end

  @doc "Returns one bounded Article-scoped Comment reconciliation batch."
  @spec reconcile_comments(atom(), struct(), [integer() | String.t()], User.t() | nil) ::
          T.domain_res([Comment.t()])
  def reconcile_comments(thread, article, inner_ids, viewer) do
    Reconcile.reconcile_comments(thread, article, inner_ids, viewer)
  end

  @doc "Returns private Comment viewer state for one public Article path."
  @spec viewer_states(map(), [integer() | String.t()], User.t()) :: T.domain_res([map()])
  def viewer_states(article_path, inner_ids, %User{} = viewer) do
    Reconcile.viewer_states(article_path, inner_ids, viewer)
  end

  @doc "Returns an ordered Comment reconciliation read model."
  @spec reconcile_states(map(), [integer() | String.t()], User.t() | nil) :: T.domain_res(map())
  def reconcile_states(article_path, inner_ids, viewer) do
    Reconcile.reconcile_states(article_path, inner_ids, viewer)
  end

  @doc "Reads the public discussion summary in the requested Community."
  def comments_state(thread, article_id, viewer, community_slug) do
    Query.comments_state(thread, article_id, viewer, community_slug)
  end

  @doc "Pages all effective participants in the requested Community."
  def paged_comments_participants(thread, article_id, pagi, community_slug) do
    Query.paged_comments_participants(thread, article_id, pagi, community_slug)
  end

  @doc "Returns an independently paged flat reply collection for one root."
  def reply_page(comment, community_slug, filter, pagi_input, user \\ nil) do
    Query.reply_page(comment, community_slug, filter, pagi_input, user)
  end

  @doc "Returns the new CommentPage contract for one public Article."
  def page(thread, article_id, community_slug, filter, pagi_input, mode, user \\ nil) do
    Query.page(thread, article_id, community_slug, filter, pagi_input, mode, user)
  end

  @doc "Pages published Comments with separate thread/filter and Pagi position."
  defdelegate paged_published_comments(user, thread, filter, pagi, viewer), to: Query

  @doc "Creates a comment using the article path, body, actor, and command identity."
  @spec create_comment(T.thread(), T.article(), String.t(), User.t(), String.t()) ::
          T.domain_res(Comment.t())
  def create_comment(thread, article, body, %User{} = user, command_id) do
    with {:ok, %{comment: comment}} <-
           create_comment_payload(thread, article, body, user, command_id) do
      {:ok, comment}
    end
  end

  @spec create_comment(Community.t(), T.thread(), T.id(), String.t(), User.t(), String.t()) ::
          T.domain_res(Comment.t())
  def create_comment(
        %Community{} = community,
        thread,
        article_id,
        body,
        %User{} = user,
        command_id
      ) do
    with {:ok, article} <-
           FrontDesk.article(
             %{community: community.slug, thread: thread, inner_id: article_id},
             user
           ),
         {:ok, %{comment: comment}} <-
           Create.execute(thread, article, body, user, command_id) do
      {:ok, comment}
    end
  end

  @doc "Builds the canonical payload for a newly created comment command."
  @spec create_comment_payload(T.thread(), T.article(), map(), User.t(), String.t()) ::
          T.domain_res(map())
  def create_comment_payload(thread, article, body, %User{} = user, command_id) do
    Create.execute(thread, article, body, user, command_id)
  end

  @doc "Creates a public Post comment and captures its user contribution in the creation event."
  def create_published_post_comment(post, body, %User{} = user, command_id) do
    post
    |> Create.published_post(body, user, command_id)
    |> CommandResult.build_post_creation()
  end

  @doc "Runs comment creation and assembles the canonical result for the article path."
  @spec create_comment_result(T.thread(), T.article(), map(), User.t(), String.t()) ::
          T.domain_res(map())
  def create_comment_result(thread, article, body, %User{} = user, command_id) do
    Create.execute(thread, article, body, user, command_id)
    |> CommandResult.build()
  end

  @doc """
  Updates one authorized Comment in its canonical aggregate transaction.

  ## Examples

      CMS.Comments.update_comment(comment, body, actor)
  """
  @spec update_comment(Comment.t(), map(), non_neg_integer(), User.t(), String.t()) ::
          T.domain_res(Update.result())
  def update_comment(%Comment{} = comment, body_bag, expected_version, %User{} = user, command_id) do
    Update.execute(comment, body_bag, expected_version, user, command_id)
  end

  @doc "Updates a Comment and returns its stable post-commit mutation result."
  @spec update_comment_result(Comment.t(), map(), non_neg_integer(), User.t(), String.t()) ::
          T.domain_res(map())
  def update_comment_result(
        %Comment{} = comment,
        body_bag,
        expected_version,
        %User{} = user,
        command_id
      ) do
    comment
    |> Update.execute(body_bag, expected_version, user, command_id)
    |> CommandResult.build()
  end

  def update_comment_result(
        %Comment{} = comment,
        body_bag,
        expected_version,
        %User{} = user,
        command_id,
        community_slug,
        annotation_notes \\ [],
        item_edits \\ []
      )
      when is_binary(community_slug) do
    with {:ok, %Community{} = community} <- FrontDesk.community(community_slug, user, []) do
      comment
      |> Update.execute(
        body_bag,
        expected_version,
        user,
        command_id,
        community,
        annotation_notes,
        item_edits
      )
      |> CommandResult.build()
    end
  end

  @doc "Deletes a comment with the actor and command identity."
  @spec delete_comment(Comment.t(), User.t(), String.t()) ::
          T.domain_res(Delete.result())
  def delete_comment(%Comment{} = comment, %User{} = user, command_id) do
    Delete.execute(comment, user, command_id)
  end

  @doc "Returns the command result for a comment deletion."
  @spec delete_comment_result(Comment.t(), User.t(), String.t()) :: T.domain_res(map())
  def delete_comment_result(%Comment{} = comment, %User{} = user, command_id) do
    comment
    |> Delete.execute(user, command_id)
    |> CommandResult.build()
  end

  @doc "Builds the deletion result for the comment in the specified community."
  def delete_comment_result(%Comment{} = comment, %User{} = user, command_id, community_slug)
      when is_binary(community_slug) do
    with {:ok, %Community{} = community} <- FrontDesk.community(community_slug, user, []) do
      comment
      |> Delete.execute(user, command_id, community)
      |> CommandResult.build()
    end
  end

  @doc "执行评论恢复命令，返回包含重放状态的命令结果。"
  def restore_comment_result(%Comment{} = comment, %User{} = user, command_id, slug) do
    with {:ok, %Community{} = community} <- FrontDesk.community(slug) do
      comment |> Delete.restore(user, command_id, community) |> CommandResult.build()
    end
  end

  @doc "Marks a Comment as the accepted solution, resolving an ID when needed and using the supplied command identity."
  @spec accept_solution(Comment.t() | T.id(), User.t(), Ecto.UUID.t()) ::
          T.domain_res(Comment.t())
  def accept_solution(%Comment{} = comment, %User{} = user, command_id) do
    Solution.accept(comment, user, command_id)
  end

  def accept_solution(comment_id, %User{} = user, command_id) do
    with {:ok, comment} <- FrontDesk.comment(comment_id, mode: :internal) do
      Solution.accept(comment, user, command_id)
    end
  end

  @doc "Revokes the accepted-solution state, resolving a Comment ID when needed and using the supplied command identity."
  @spec revoke_solution(Comment.t() | T.id(), User.t(), Ecto.UUID.t()) ::
          T.domain_res(Comment.t())
  def revoke_solution(%Comment{} = comment, %User{} = user, command_id) do
    Solution.revoke(comment, user, command_id)
  end

  def revoke_solution(comment_id, %User{} = user, command_id) do
    with {:ok, comment} <- FrontDesk.comment(comment_id, mode: :internal) do
      Solution.revoke(comment, user, command_id)
    end
  end

  @doc "Creates a reply to a comment using actor and command identity."
  @spec reply_comment(Comment.t() | T.id(), String.t(), User.t(), String.t()) ::
          T.domain_res(Comment.t())
  def reply_comment(comment_or_id, body, %User{} = user, command_id) do
    with {:ok, %{comment: comment}} <-
           reply_comment_payload(comment_or_id, body, user, command_id) do
      {:ok, comment}
    end
  end

  @doc "Builds the command payload for a reply to a comment."
  @spec reply_comment_payload(Comment.t() | T.id(), String.t(), User.t(), String.t()) ::
          T.domain_res(map())

  def reply_comment_payload(%Comment{} = comment, body, %User{} = user, command_id) do
    Create.reply(comment, body, user, command_id)
  end

  def reply_comment_payload(comment_id, body, %User{} = user, command_id) do
    with {:ok, comment} <- FrontDesk.comment(comment_id, mode: :internal) do
      Create.reply(comment, body, user, command_id)
    end
  end

  @doc "Creates a reply and assembles its canonical result from the parent comment."
  @spec reply_comment_result(Comment.t() | T.id(), String.t(), User.t(), String.t()) ::
          T.domain_res(map())
  def reply_comment_result(%Comment{} = comment, body, %User{} = user, command_id) do
    comment
    |> Create.reply(body, user, command_id)
    |> CommandResult.build()
  end

  def reply_comment_result(comment_id, body, %User{} = user, command_id) do
    with {:ok, comment} <- FrontDesk.comment(comment_id, mode: :internal) do
      reply_comment_result(comment, body, user, command_id)
    end
  end

  @doc "Replies through the Community binding selected by the public Comment path."
  def reply_comment_result(%Comment{} = comment, body, %User{} = user, command_id, community_slug)
      when is_binary(community_slug) do
    with {:ok, %Community{} = community} <- FrontDesk.community(community_slug, user, []) do
      comment
      |> Create.reply(body, user, command_id, community)
      |> CommandResult.build()
    end
  end

  @doc "Creates a comment and records the non-Post contribution in the command transaction."
  def create_contributing_comment(thread, article, body, %User{} = user, command_id) do
    thread
    |> Create.create(article, body, user, command_id, true)
    |> CommandResult.build()
    |> revalidate_contribution(user, thread != :post)
  end

  @doc "Replies and records the contribution in the command transaction."
  def reply_with_contribution(
        %Comment{} = comment,
        body,
        %User{} = user,
        command_id,
        community_slug
      )
      when is_binary(community_slug) do
    with {:ok, %Community{} = community} <- FrontDesk.community(community_slug, user, []) do
      comment
      |> Create.reply(body, user, command_id, community, true)
      |> CommandResult.build()
      |> revalidate_contribution(user, true)
    end
  end

  defp revalidate_contribution({:ok, _result} = success, user, true) do
    Analysis.revalidate_comment_user(user.id)
    success
  end

  defp revalidate_contribution(result, _user, _enabled), do: result

  @doc "Pins the supplied comment using the actor and command identity."
  @spec pin_comment(Comment.t() | T.id(), User.t(), Ecto.UUID.t()) ::
          T.domain_res(Comment.t())
  def pin_comment(%Comment{} = comment, %User{} = user, command_id) do
    StateChange.execute(:pin, comment, user, command_id)
  end

  def pin_comment(comment_id, %User{} = user, command_id) do
    with {:ok, comment} <- FrontDesk.comment(comment_id, mode: :internal) do
      pin_comment(comment, user, command_id)
    end
  end

  @doc "Removes the pin from the supplied comment using the command identity."
  @spec undo_pin_comment(Comment.t() | T.id(), User.t(), Ecto.UUID.t()) ::
          T.domain_res(Comment.t())
  def undo_pin_comment(%Comment{} = comment, %User{} = user, command_id) do
    StateChange.execute(:undo_pin, comment, user, command_id)
  end

  def undo_pin_comment(comment_id, %User{} = user, command_id) do
    with {:ok, comment} <- FrontDesk.comment(comment_id, mode: :internal) do
      undo_pin_comment(comment, user, command_id)
    end
  end

  @doc """
  Folds one Comment for an authorized actor.

  ## Examples

      CMS.Comments.fold_comment(comment, actor)
  """
  @spec fold_comment(Comment.t() | T.id(), User.t()) :: T.domain_res(Comment.t())
  def fold_comment(%Comment{} = comment, %User{} = user) do
    StateChange.execute(:fold, comment, user)
  end

  def fold_comment(comment_id, %User{} = user) do
    with {:ok, comment} <- FrontDesk.comment(comment_id, mode: :internal) do
      fold_comment(comment, user)
    end
  end

  @doc """
  Restores one folded Comment for an authorized actor.

  ## Examples

      CMS.Comments.unfold_comment(comment, actor)
  """
  @spec unfold_comment(Comment.t() | T.id(), User.t()) :: T.domain_res(Comment.t())
  def unfold_comment(%Comment{} = comment, %User{} = user) do
    StateChange.execute(:unfold, comment, user)
  end

  def unfold_comment(comment_id, %User{} = user) do
    with {:ok, comment} <- FrontDesk.comment(comment_id, mode: :internal) do
      unfold_comment(comment, user)
    end
  end
end
