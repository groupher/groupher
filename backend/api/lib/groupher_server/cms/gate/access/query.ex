defmodule GroupherServer.CMS.Gate.Access.Query do
  @moduledoc """
  Internal Access facade for single-resource access checks.

  This module is the internal implementation behind `CMS.Gate`. Resource-specific
  loading and policy evaluation remain in `Access.Check`; aggregate commands enter
  the transaction and lock through the facade's `with_*` callbacks.

      Simple check
        -> access_check -> short transaction -> Decision

      Aggregate command
        -> with_check -> aggregate transaction + lock
             -> canonical load + policy -> command callback
             -> commit / rollback

  Resource policies remain separated by resource type beneath `Access.Check`
  and return only `:ok` or `{:error, reason}`.
  """

  require GroupherServer.CMS.Gate.ErrorCat

  import Ecto.Query

  alias GroupherServer.{Accounts, CommandPipeline, CMS, Repo}
  alias CommandPipeline.StageContext

  alias Accounts.Model.User
  alias CMS.Gate.Access.{Check, Load, Policy}
  alias CMS.Gate.Access.Policy.Application, as: ApplicationPolicy
  alias CMS.Gate.{Decision, ErrorCat}
  alias CMS.{Articles, FrontDesk}
  alias CMS.Model.{Article, Comment, Community}
  alias CMS.Model.CommunityApplication
  alias CMS.Articles.MutationLock

  @article_models [Article]

  @doc """
  Authorizes one resource and returns its canonical loaded representation.

  This compatibility entry is appropriate for a check that does not own a
  larger command callback. Aggregate commands should use `with_check/4`.

  ## Examples

      Gate.Access.access_check(actor, :edit, comment)
      #=> {:ok, canonical_comment} | {:error, %Gate.Decision{}}
  """
  @spec access_check(term(), atom(), term()) ::
          {:ok, term()} | {:error, GroupherServer.CMS.Gate.Decision.t()}
  def access_check(actor, action, %Community{} = resource) do
    Check.community(actor, action, resource)
  end

  def access_check(actor, action, %Comment{} = resource) do
    Check.comment(actor, action, resource)
  end

  def access_check(actor, :manage_coauthors, %Article{} = resource) do
    case Repo.transaction(fn -> Check.article(actor, :manage_coauthors, resource) end) do
      {:ok, result} -> result
      {:error, ErrorCat.error_pattern() = error} -> {:error, Decision.deny(error)}
      {:error, _reason} -> {:error, Decision.deny(ErrorCat.resource_not_found())}
    end
  end

  def access_check(actor, action, %Article{} = resource) do
    Check.article(actor, action, resource)
  end

  def access_check(actor, action, %model{} = resource)
      when model in @article_models do
    Check.article(actor, action, resource)
  end

  def access_check(
        actor,
        action,
        %{id: article_id, thread: thread, community: %Community{} = community}
      )
      when is_binary(article_id) and thread in [:post, :blog, :changelog, :doc] do
    case Repo.get(Article, article_id) do
      %Article{} = article -> Check.article(actor, action, article, community)
      nil -> {:error, Decision.deny(ErrorCat.resource_not_found())}
    end
  end

  def access_check(actor, action, %{id: article_id, thread: thread})
      when is_binary(article_id) and thread in [:post, :blog, :changelog, :doc] do
    case Repo.get(Article, article_id) do
      %Article{} = article -> Check.article(actor, action, article)
      nil -> {:error, Decision.deny(ErrorCat.resource_not_found())}
    end
  end

  def access_check(_actor, _action, _resource) do
    {:error, Decision.deny(ErrorCat.unsupported_resource())}
  end

  @doc "Checks Community admission against facts in the caller's read-only snapshot."
  def community_snapshot_check(actor, action, %Community{} = community) do
    Check.community_snapshot(actor, action, community)
  end

  def community_snapshot_check(_, _, _) do
    {:error, Decision.deny(ErrorCat.unsupported_resource())}
  end

  @doc """
  Loads and authorizes a resource while joining the caller-owned transaction.

  Unlike `with_check/4`, this API never starts or commits a transaction and
  never accepts a business callback. It is the only Gate entry used by a
  command pipeline runner, and it fails unless the runner is currently
  executing the declared `gate` stage.
  """
  def check_in_transaction(actor, action, resource)

  def check_in_transaction(actor, action, %Community{} = community) do
    with {:ok, :pass} <- require_transaction() do
      query = from(record in Community, where: record.id == ^community.id, lock: "FOR UPDATE")

      case Repo.one(query) do
        %Community{} = canonical ->
          Check.with_authorized_community(actor, action, canonical, fn value -> {:ok, value} end)
          |> normalize_join_decision()

        nil ->
          {:error, ErrorCat.resource_not_found()}
      end
    end
  end

  def check_in_transaction(actor, action, %Comment{} = comment) do
    with {:ok, :pass} <- require_transaction(),
         {:ok, %Community{} = community} <- CMS.Comments.RequestCommunity.resolve(comment) do
      admit_comment(actor, action, comment, community, fn value -> {:ok, value} end)
    end
  end

  def check_in_transaction(actor, :manage_coauthors, %Article{} = article) do
    with {:ok, :pass} <- require_transaction() do
      Check.article(actor, :manage_coauthors, article)
      |> normalize_join_decision()
    end
  end

  def check_in_transaction(_actor, _action, _resource) do
    {:error, ErrorCat.unsupported_resource()}
  end

  @doc "Checks a Community workflow action within the caller transaction and row lock."
  def check_community_workflow_in_transaction(actor, action, %Community{id: community_id}) do
    query = from(record in Community, where: record.id == ^community_id, lock: "FOR UPDATE")

    with {:ok, :pass} <- require_caller_transaction(),
         %Community{} = canonical <- Repo.one(query) do
      Check.with_authorized_community(actor, action, canonical, fn value -> {:ok, value} end)
      |> normalize_join_decision()
    else
      nil -> {:error, ErrorCat.resource_not_found()}
      {:error, reason} -> {:error, reason}
    end
  end

  def check_community_workflow_in_transaction(_actor, _action, _community) do
    {:error, ErrorCat.unsupported_resource()}
  end

  @doc "Checks Post discussion admission using only the requested community."
  def post_comment(%User{id: user_id} = actor, article_id, %Community{id: community_id})
      when is_binary(article_id) and is_integer(community_id) do
    with {:ok, :pass} <- require_transaction(),
         {:ok, :pass} <- active_interaction_actor(user_id),
         {:ok, :pass} <- MutationLock.admit_post_comment(article_id, community_id) do
      CMS.Gate.Access.PostComment.load(actor, article_id, community_id)
    end
  end

  def post_comment(_actor, _id, _community), do: {:error, ErrorCat.scope_context_missing()}

  @doc "Restricts an INSERT SELECT to the requested public, writable ordinary Article binding."
  def article_upvote_query(
        %User{id: user_id},
        %{id: article_id, thread: thread, community: %Community{id: community_id}}
      )
      when is_integer(user_id) and is_binary(article_id) and is_integer(community_id) and
             thread in [:post, :blog, :changelog] do
    with {:ok, :pass} <- require_transaction(),
         {:ok, :pass} <- active_interaction_actor(user_id),
         %Ecto.Query{} = public <-
           CMS.Gate.scope(Article, nil, :read, CMS.Gate.Context.Scope.Article.public(thread)) do
      query =
        from(
          [a, gate_article_binding: b, gate_article_lifecycle: al, gate_community_lifecycle: cl] in public,
          where: a.id == ^article_id and b.community_id == ^community_id and b.thread == ^thread,
          where:
            al.state == ^Policy.Article.interaction_state() and
              cl.state in ^CMS.Communities.Lifecycle.writable_states(),
          lock: fragment("FOR KEY SHARE OF ?", b)
        )

      {:ok, query}
    end
  end

  def article_upvote_query(%User{}, _target), do: {:error, ErrorCat.scope_context_missing()}
  def article_upvote_query(_actor, _target), do: {:error, ErrorCat.permission_denied()}

  @doc "Reuses the regular write policy to distinguish a duplicate from denied admission."
  def article_upvote_denial(
        %User{} = actor,
        %{id: article_id, thread: thread, community: %Community{} = community}
      )
      when thread in [:post, :blog, :changelog] do
    with {:ok, :pass} <- require_caller_transaction(),
         %Article{} = article <- Repo.get(Article, article_id),
         {:ok, context} <- Load.article_in_community(nil, community, thread, article, :snapshot),
         {:ok, :pass} <- Policy.article(actor, :upvote, context),
         {:ok, _article} <-
           visible_interaction_target(%{context.article | community: context.community}, :upvote) do
      {:ok, :pass}
    else
      nil -> {:error, ErrorCat.resource_not_found()}
      {:error, _} = error -> normalize_decision(error)
    end
  end

  def article_upvote_denial(%User{}, _target), do: {:error, ErrorCat.scope_context_missing()}
  def article_upvote_denial(_actor, _target), do: {:error, ErrorCat.permission_denied()}

  @doc "Joins the pipeline transaction for one Article or Comment interaction target."
  def check_interaction_in_transaction(%User{id: user_id} = actor, action, %Comment{} = comment) do
    with {:ok, :pass} <- require_transaction(),
         {:ok, :pass} <- active_interaction_actor(user_id),
         {:ok, %Community{} = community} <-
           CMS.Comments.RequestCommunity.resolve(comment, view: :dashboard) do
      admit_comment(actor, action, comment, community, fn value -> {:ok, value} end)
    end
  end

  def check_interaction_in_transaction(
        %User{id: user_id} = actor,
        action,
        %{id: article_id, thread: thread, community: %Community{} = community}
      )
      when is_binary(article_id) and thread in [:post, :blog, :changelog, :doc] do
    with {:ok, :pass} <- require_transaction(),
         {:ok, :pass} <- active_interaction_actor(user_id) do
      check_in_transaction(actor, action, %{id: article_id, thread: thread}, community)
    end
  end

  def check_interaction_in_transaction(_actor, _action, _resource) do
    {:error, ErrorCat.scope_context_missing()}
  end

  # Identity retirement acquires FOR UPDATE before removing facts. Taking a
  # compatible shared identity lock before target locks prevents stale actors
  # from creating new relationships after retirement.
  defp active_interaction_actor(user_id) do
    query =
      from(u in User,
        where: u.id == ^user_id and is_nil(u.interaction_detached_at),
        select: u.id,
        lock: "FOR KEY SHARE"
      )

    case Repo.one(query) do
      nil -> {:error, ErrorCat.permission_denied()}
      _id -> {:ok, :pass}
    end
  end

  defp active_participation_actor(%User{id: user_id}, action)
       when action in [:create_comment, :reply_comment] do
    active_interaction_actor(user_id)
  end

  defp active_participation_actor(_actor, _action), do: {:ok, :pass}

  @doc "Returns the canonical Comment together with its canonical parent Article."
  def check_comment_in_transaction(actor, action, %Comment{} = comment) do
    case CMS.Comments.RequestCommunity.resolve(comment) do
      {:ok, %Community{} = community} ->
        check_comment_in_transaction(actor, action, comment, community)

      {:error, _reason} = error ->
        error
    end
  end

  @doc "Locks the requested parent binding before checking Comment write permission."
  def check_comment_in_transaction(actor, action, %Comment{} = comment, %Community{} = community) do
    with {:ok, :pass} <- require_transaction(),
         {:ok, :pass} <- active_participation_actor(actor, action) do
      admit_comment(actor, action, comment, community, fn canonical, parent ->
        {:ok, {canonical, parent}}
      end)
    end
  end

  defp admit_comment(actor, action, comment, community, callback) do
    mode = if action in [:upvote, :emotion, :reply_comment], do: :shared, else: :exclusive

    with {:ok, thread} <- FrontDesk.thread_of(comment),
         {:ok, article} <- parent_article(comment),
         {:ok, :pass} <- MutationLock.admit([article.id], [community.id], :shared),
         {:ok, :pass} <- MutationLock.lock_comment(comment.id, mode) do
      Check.with_authorized_comment(
        actor,
        action,
        {community, thread, article, comment},
        callback,
        :snapshot
      )
    end
  end

  @doc "Joins the caller transaction for an Article binding check."
  def check_in_transaction(actor, action, resource, community)

  def check_in_transaction(actor, action, %Article{} = article, %Community{} = community) do
    with {:ok, :pass} <- require_transaction(),
         {:ok, :pass} <- active_participation_actor(actor, action) do
      admit_article(actor, action, article, community, article_lock_mode(action))
    end
  end

  def check_in_transaction(
        actor,
        action,
        %{id: article_id, thread: thread},
        %Community{} = community
      )
      when is_binary(article_id) and thread in [:post, :blog, :changelog, :doc] do
    case Repo.get(Article, article_id) do
      %Article{} = article ->
        check_in_transaction(actor, action, article, community)

      nil ->
        {:error, ErrorCat.resource_not_found()}
    end
  end

  @doc "Checks a draft-only edit in a pipeline transaction under shared Article admission."
  def check_working_copy_save_in_transaction(
        actor,
        action,
        %Article{thread: thread} = article,
        %Community{} = community
      )
      when thread in [:post, :blog, :changelog, :doc] and action in [:edit, :edit_article] do
    with {:ok, :pass} <- require_transaction() do
      admit_article(actor, action, article, community, :shared)
    end
  end

  def check_working_copy_save_in_transaction(_, _, _, _) do
    {:error, ErrorCat.unsupported_resource()}
  end

  @doc "Rechecks edit access when returning the saved draft to its editor."
  def check_working_copy_read_in_transaction(
        actor,
        %Article{thread: thread} = article,
        %Community{} = community
      )
      when thread in [:post, :blog, :changelog, :doc] do
    with {:ok, :pass} <- require_caller_transaction() do
      admit_article(actor, :edit, article, community, :shared)
    end
  end

  def check_working_copy_read_in_transaction(_, _, _) do
    {:error, ErrorCat.unsupported_resource()}
  end

  defp article_lock_mode(action) when action in [:upvote, :collect, :emotion, :create_comment] do
    :shared
  end

  defp article_lock_mode(action)
       when action in [:move, :mirror, :unmirror, :community_hide, :community_restore] do
    :binding_write
  end

  defp article_lock_mode(_action), do: :exclusive

  defp admit_article(actor, action, article, community, mode) do
    with {:ok, :pass} <- MutationLock.admit([article.id], [community.id], mode) do
      Check.with_authorized_article_binding(
        actor,
        action,
        {community, article},
        fn value -> visible_interaction_target(value, action) end,
        :snapshot
      )
    end
  end

  defp visible_interaction_target(
         %Article{thread: thread, community: community} = article,
         action
       )
       when action in [:upvote, :emotion, :collect] do
    context =
      if thread == :doc do
        CMS.Gate.Context.Scope.Doc.public()
      else
        CMS.Gate.Context.Scope.Article.public(thread)
      end

    visible =
      Article
      |> CMS.Gate.scope(nil, :read, context)
      |> where(
        [a, gate_article_binding: b],
        a.id == ^article.id and b.community_id == ^community.id
      )
      |> Repo.exists?()

    if visible, do: {:ok, article}, else: {:error, Decision.deny(ErrorCat.permission_denied())}
  end

  defp visible_interaction_target(article, _action), do: {:ok, article}

  defp require_transaction do
    cond do
      not Repo.in_transaction?() -> {:error, ErrorCat.gate_transaction_required()}
      StageContext.current() != :gate -> {:error, ErrorCat.gate_stage_required()}
      true -> {:ok, :pass}
    end
  end

  defp require_caller_transaction do
    if Repo.in_transaction?() do
      {:ok, :pass}
    else
      {:error, ErrorCat.gate_transaction_required()}
    end
  end

  @doc """
  Runs authorization and a command callback in one aggregate transaction.

  The callback receives the canonical resource loaded after the advisory lock
  is acquired. It must return `{:ok, result}` or `{:error, reason}`; any other
  shape becomes `unexpected_callback_result`, while raise/throw/exit propagate
  after rollback. An internal arity-2 callback may additionally receive the
  canonical parent aggregate; this keeps parent reuse inside the Gate/Command
  boundary without exposing the Access Context.

  ## Examples

      Gate.Access.with_check(actor, :edit, comment, fn canonical ->
        ORM.update(canonical, attrs)
      end)
  """
  @spec with_check(
          term(),
          atom(),
          struct(),
          (struct(), struct() -> {:ok, term()} | {:error, term()})
          | (struct() -> {:ok, term()} | {:error, term()})
        ) ::
          {:ok, term()} | {:error, term()}
  def with_check(actor, action, %Comment{} = comment, callback)
      when is_function(callback, 1) or is_function(callback, 2) do
    with {:ok, thread} <- FrontDesk.thread_of(comment),
         {:ok, article} <- parent_article(comment),
         {:ok, %Community{} = community} <- CMS.Comments.RequestCommunity.resolve(comment) do
      transact_parent(community, article, nil, fn ->
        Check.with_authorized(actor, action, {community, thread, article, comment}, callback)
      end)
      |> normalize_decision()
    else
      nil -> {:error, ErrorCat.resource_not_found()}
      {:error, %Decision{} = decision} -> {:error, Decision.primary_error(decision)}
      {:error, reason} -> {:error, reason}
    end
  end

  def with_check(actor, action, %model{} = article, callback)
      when model in @article_models and is_function(callback, 1) do
    _ = {actor, action, article, callback}
    {:error, ErrorCat.scope_context_missing()}
  end

  def with_check(actor, action, %{id: article_id, thread: thread}, callback)
      when is_binary(article_id) and thread in [:post, :blog, :changelog] and
             is_function(callback, 1) do
    case Repo.get(Article, article_id) do
      %Article{} = article -> with_check(actor, action, article, callback)
      nil -> {:error, ErrorCat.resource_not_found()}
    end
  end

  def with_check(_actor, _action, _resource, _callback) do
    {:error, ErrorCat.unsupported_resource()}
  end

  @doc """
  Runs authorization and a Community callback in one aggregate transaction.

  ## Examples

      Gate.Access.with_community_check(actor, :update, community, fn canonical ->
        {:ok, canonical}
      end)
  """
  @spec with_community_check(
          term(),
          atom(),
          Community.t(),
          (Community.t() -> {:ok, term()} | {:error, term()})
        ) :: {:ok, term()} | {:error, term()}
  def with_community_check(actor, action, %Community{id: community_id}, callback)
      when is_function(callback, 1) do
    query = from(record in Community, where: record.id == ^community_id, lock: "FOR UPDATE")

    Repo.transact(fn ->
      case Repo.one(query) do
        %Community{} = canonical ->
          Check.with_authorized_community(actor, action, canonical, callback)

        nil ->
          {:error, ErrorCat.resource_not_found()}
      end
    end)
    |> normalize_decision()
  end

  @doc "Runs Community Application admission and callback in the application lock."
  def with_application_check(actor, action, %CommunityApplication{id: application_id}, callback)
      when is_function(callback, 1) do
    query =
      from(application in CommunityApplication,
        where: application.id == ^application_id,
        lock: "FOR UPDATE"
      )

    Repo.transact(fn ->
      case Repo.one(query) do
        %CommunityApplication{} = canonical ->
          case ApplicationPolicy.check_access(actor, action, canonical) do
            {:ok, :pass} -> callback.(canonical)
            {:error, reason} -> {:error, reason}
          end

        nil ->
          {:error, ErrorCat.resource_not_found()}
      end
    end)
  end

  @doc "Locks and authorizes a Community Application inside the pipeline transaction."
  def check_application_in_transaction(
        actor,
        action,
        %CommunityApplication{id: application_id}
      ) do
    query =
      from(application in CommunityApplication,
        where: application.id == ^application_id,
        lock: "FOR UPDATE"
      )

    with {:ok, :pass} <- require_transaction(),
         %CommunityApplication{} = canonical <- Repo.one(query),
         {:ok, :pass} <- ApplicationPolicy.check_access(actor, action, canonical) do
      {:ok, canonical}
    else
      nil -> {:error, ErrorCat.resource_not_found()}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc "Checks Community creation inside the pipeline transaction."
  def check_community_create_in_transaction(actor, target) do
    with {:ok, :pass} <- require_transaction(),
         {:ok, :pass} <- CMS.Gate.Access.Policy.Community.check_create(actor) do
      {:ok, target}
    end
  end

  @doc "Runs an ordinary Article command against an explicit ArticleBinding binding."
  @spec with_community_check(
          term(),
          atom(),
          Community.t(),
          Article.t(),
          (Article.t() -> {:ok, term()} | {:error, term()})
        ) :: {:ok, term()} | {:error, term()}
  def with_community_check(
        actor,
        action,
        %Community{} = community,
        %Article{} = article,
        callback
      )
      when is_function(callback, 1) do
    Articles.MutationLock.transact_article(community, article, fn ->
      Check.with_authorized_article_binding(actor, action, {community, article}, callback)
    end)
    |> normalize_decision()
  end

  defp normalize_decision({:error, %Decision{} = decision}) do
    {:error, Decision.primary_error(decision)}
  end

  defp normalize_decision(result), do: result

  defp normalize_join_decision(result), do: result

  defp parent_article(%Comment{article_id: article_id}) when is_binary(article_id) do
    case Repo.get(Article, article_id) do
      %Article{} = article -> {:ok, article}
      nil -> {:error, ErrorCat.resource_not_found()}
    end
  end

  defp parent_article(_comment), do: {:error, ErrorCat.resource_not_found()}

  defp transact_parent(community, article, _unused, fun) do
    Articles.MutationLock.transact_article(community, article, fun)
  end
end
