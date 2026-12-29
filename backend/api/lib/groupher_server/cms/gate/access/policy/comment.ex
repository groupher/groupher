defmodule GroupherServer.CMS.Gate.Access.Policy.Comment do
  @moduledoc """
  Effective mutation admission for a loaded Comment.

  A Comment inherits the write capability of its parent Article and Community;
  neither ancestor state is copied into the Comment Lifecycle row. Current
  Article Passport facts and Comment-owner fallback are checked here. Commands
  invoke this policy inside their transaction, independent of the transport.

  Business position:

      loaded Comment + Context
        -> Gate Access
        -> effective lifecycle admission

  This is the policy stage only: callers must first build the typed Access
  context, while Gate Access owns loading, transaction checks, and row locks.
  A successful decision is `{:ok, :pass}`; a denial is a typed Gate ErrorCat
  error. It does not write Lifecycle state.
  """

  alias GroupherServer.{Accounts, CMS, Passport}
  alias Passport.GateAction, as: Action

  alias Accounts.Model.User
  alias CMS.Communities
  alias CMS.Communities.Enable
  alias CMS.Gate.Context.Access.Comment, as: CommentContext
  alias CMS.Gate.ErrorCat
  alias CMS.Model.{CommentLifecycle, Community}

  @actions [
    :reply_comment,
    :edit,
    :delete,
    :upvote,
    :emotion,
    :report,
    :pin,
    :undo_pin,
    :accept_solution,
    :revoke_solution
  ]
  @solution_actions [:accept_solution, :revoke_solution]

  @doc "Checks Comment mutation admission without loading or locking resources."
  @spec check_access(User.t() | nil, atom(), CommentContext.t()) ::
          {:ok, :pass} | {:error, ErrorCat.error()}
  def check_access(%User{type: :registered} = user, :restore, %CommentContext{} = context) do
    import Ecto.Query

    with {:ok, community} <- community(context),
         {:ok, true} <- Communities.Lifecycle.can_write(community),
         {:ok, :pass} <- article_mutable(context),
         {:ok, article} <- article(context),
         true <- context.comment_lifecycle.state in [:deleted, :visible],
         true <- article.thread == :post,
         {:ok, true} <-
           CMS.Passport.Authorization.check(user, Action.review_decide(), %{community: community}),
         true <-
           GroupherServer.Repo.exists?(
             from(a in CMS.Model.CommunityAdmin,
               join: w in CMS.Model.CommunityWidget,
               on: w.community_id == a.community_id,
               join: source in CMS.Model.WidgetSubmission,
               on: source.widget_id == w.id,
               where: source.comment_id == ^context.comment.id,
               where: a.user_id == ^user.id and a.community_id == ^community.id
             )
           ),
         {:ok, :pass} <- public_readable(context) do
      {:ok, :pass}
    else
      {:error, _} = error -> error
      _ -> {:error, ErrorCat.permission_denied()}
    end
  end

  def check_access(%User{} = user, action, %CommentContext{} = context)
      when action in @actions do
    with {:ok, community} <- community(context),
         {:ok, true} <- Communities.Lifecycle.can_write(community),
         {:ok, _} <- article_mutable(context),
         {:ok, _} <- comment_mutable(context),
         {:ok, :pass} <- public_readable(context),
         {:ok, _} <- action_allowed(user, action, context) do
      {:ok, :pass}
    else
      {:ok, false} -> {:error, ErrorCat.ancestor_community_not_writable()}
      {:error, _reason} = error -> error
    end
  end

  def check_access(nil, action, _context) when action in @actions do
    {:error, ErrorCat.permission_denied()}
  end

  def check_access(_user, _action, _context), do: {:error, ErrorCat.unknown_action()}

  defp public_readable(%{public_readable?: true}), do: {:ok, :pass}
  defp public_readable(_context), do: {:error, ErrorCat.permission_denied()}

  defp article_mutable(%{article_lifecycle: %{state: :published}}), do: {:ok, :pass}

  defp article_mutable(%{article_lifecycle: %{state: :archived}}) do
    {:error, ErrorCat.ancestor_article_archived()}
  end

  defp article_mutable(%{article_lifecycle: %{state: :deleted}}) do
    {:error, ErrorCat.ancestor_article_deleted()}
  end

  defp article_mutable(%{article_lifecycle: %{state: :destroy}}) do
    {:error, ErrorCat.ancestor_article_destroyed()}
  end

  defp article_mutable(_context), do: {:error, ErrorCat.lifecycle_not_loaded()}

  defp community(%{community: %Community{} = community}), do: {:ok, community}
  defp community(_context), do: {:error, ErrorCat.lifecycle_not_loaded()}

  defp article(%{article: article}) when is_map(article), do: {:ok, article}
  defp article(_context), do: {:error, ErrorCat.lifecycle_not_loaded()}

  defp comment_mutable(%{comment_lifecycle: %CommentLifecycle{state: :visible}}), do: {:ok, :pass}

  defp comment_mutable(%{comment_lifecycle: %CommentLifecycle{state: :deleted}}) do
    {:error, ErrorCat.comment_deleted()}
  end

  defp comment_mutable(%{comment_lifecycle: %CommentLifecycle{state: :destroy}}) do
    {:error, ErrorCat.comment_destroyed()}
  end

  defp comment_mutable(_context), do: {:error, ErrorCat.lifecycle_not_loaded()}

  defp action_allowed(_user, :reply_comment, context) do
    with {:ok, article} <- article(context),
         {:ok, _} <- Enable.comment?(article) do
      {:ok, :pass}
    end
  end

  defp action_allowed(%User{id: actor_id}, action, %{
         article_author_user_id: actor_id,
         article_cat: :qa
       })
       when action in @solution_actions do
    {:ok, :pass}
  end

  defp action_allowed(_user, action, %{article_cat: :qa})
       when action in @solution_actions do
    {:error, ErrorCat.permission_denied()}
  end

  defp action_allowed(_user, action, _context)
       when action in @solution_actions do
    {:error, ErrorCat.solution_not_supported()}
  end

  defp action_allowed(_user, action, _context)
       when action in [:upvote, :emotion, :report] do
    {:ok, :pass}
  end

  defp action_allowed(%User{} = user, action, context)
       when action in [:edit, :delete, :pin] do
    with {:ok, passport_action} <- passport_action(action),
         {:ok, community} <- community(context) do
      authorize_passport(user, passport_action, community, context)
    end
  end

  defp action_allowed(%User{} = user, :undo_pin, context) do
    with {:ok, community} <- community(context) do
      authorize_passport(user, Action.comment_undo_pin(), community, context)
    end
  end

  defp action_allowed(_user, _action, _context), do: {:error, ErrorCat.unknown_action()}

  defp passport_action(:edit), do: {:ok, Action.comment_update()}
  defp passport_action(:delete), do: {:ok, Action.comment_delete()}
  defp passport_action(:pin), do: {:ok, Action.comment_pin()}

  defp authorize_passport(user, action, _community, context) do
    with {:ok, %{scope: :article}} <- GroupherServer.Passport.action(action),
         %GroupherServer.Passport.Scope.Article{article_id: article_id} = scope <-
           Map.get(context, :article_passport_scope),
         true <- article_id == Map.get(Map.get(context, :article), :id),
         allowed <-
           Map.get(context, :comment_author_user_id) == user.id or
             GroupherServer.Passport.allowed?(user, scope, action) == {:ok, true},
         true <- allowed do
      {:ok, :pass}
    else
      {:error, :unknown_action} -> {:error, ErrorCat.unknown_action()}
      {:ok, _metadata} -> {:error, ErrorCat.permission_denied()}
      _ -> {:error, ErrorCat.permission_denied()}
    end
  end
end
