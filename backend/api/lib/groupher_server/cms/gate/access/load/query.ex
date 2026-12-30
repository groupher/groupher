defmodule GroupherServer.CMS.Gate.Access.Load.Query do
  @moduledoc """
  Loads the authoritative facts required by Gate resource policies.

  Each function is named after the resource whose access context it builds.
  Loading happens inside the transaction and lock boundary established by the
  corresponding `Access.Check` function.

  Business position:

      Access.Check resource function
        -> Access.Load resource function
        -> locked canonical facts
        -> typed Access Context
  """

  require GroupherServer.CMS.Gate.ErrorCat

  import Ecto.Query

  alias GroupherServer.{CMS, Repo}

  alias CMS.Gate.Access.Load.Queries
  alias CMS.Gate.Context.Access.Article, as: ArticleContext
  alias CMS.Gate.Context.Access.Comment, as: CommentContext
  alias CMS.Gate.Context.Access.Community, as: CommunityContext
  alias CMS.Gate.Context.Access.Doc, as: DocContext
  alias CMS.Gate.{ErrorCat, Config}
  alias CMS.Model.Comment
  alias GroupherServer.{Accounts}
  alias Accounts.Model.User

  alias CMS.Model.{
    ArticleLifecycle,
    ArticleReviewBlock,
    Article,
    ArticleBinding,
    CommentLifecycle,
    Community,
    CommunityLifecycle,
    ArticlePublic,
    PostState
  }

  @article_threads Config.ordinary_article_threads()

  @doc "Loads a branch-free Doc and its current site, lifecycle and review facts."
  def doc_site(actor, %Community{} = community, %Article{thread: :doc} = resource) do
    load_doc_site(actor, community, resource, :locked)
  end

  def doc_site(_, _, _), do: {:error, ErrorCat.gate_resource_mismatch()}

  @doc "Loads the same Doc policy facts without row locks in a read-only snapshot."
  def doc_site_snapshot(actor, %Community{} = community, %Article{thread: :doc} = resource) do
    load_doc_site(actor, community, resource, :snapshot)
  end

  def doc_site_snapshot(_, _, _), do: {:error, ErrorCat.gate_resource_mismatch()}

  @doc "在调用方已准入的事务中按请求集合加载所有 Doc 的类型化事实。"
  def doc_sites(%User{} = actor, %Community{} = site, ids, locked) when is_list(ids) do
    with true <- Repo.in_transaction?(),
         %Community{} = community <- Repo.get(Community, site.id),
         %CommunityLifecycle{} = lifecycle <- Queries.community_lifecycle(site.id),
         {:ok, scopes} <- community_passport_scopes(actor, community),
         {:ok, resources} <- doc_resources(site, ids, locked),
         articles = Repo.preload(resources.articles, author: :user),
         {:ok, memberships} <-
           CMS.Gate.PassportAccess.article_scopes(actor, articles, scopes.global.global) do
      facts = doc_facts(site, ids)
      community = %{community | lifecycle: lifecycle}

      contexts =
        Map.new(articles, fn article ->
          id = article.id
          reviews = Map.get(facts.reviews, id, [])

          context = %DocContext{
            doc: article,
            community: community,
            community_lifecycle: lifecycle,
            doc_lifecycle: resources.lifecycles[id],
            passport_global_scope: scopes.global,
            community_passport_scope: scopes.community,
            article_passport_scope: memberships[id],
            public_available?: MapSet.member?(facts.public, id),
            trashed?: MapSet.member?(facts.trash, id),
            review_scope_keys: reviews,
            review_restricted?: reviews != []
          }

          {id, context}
        end)

      {:ok, contexts}
    else
      nil -> {:error, ErrorCat.lifecycle_not_found()}
      false -> {:error, ErrorCat.permission_denied()}
      {:error, :invalid_scope} -> {:error, ErrorCat.permission_denied()}
      {:error, _} = error -> error
    end
  end

  def doc_sites(_, _, _, _), do: {:error, ErrorCat.gate_resource_mismatch()}

  defp doc_resources(site, ids, nil) do
    articles = Repo.all(from(a in Article, where: a.id in ^ids, order_by: a.id))

    if length(articles) == length(ids) do
      load_doc_resources(site, ids, articles)
    else
      {:error, :invalid_doc_identity}
    end
  end

  defp doc_resources(site, ids, %{articles: articles, bindings: bindings, lifecycles: states}) do
    valid =
      Enum.all?(ids, fn id ->
        match?(%Article{id: ^id, thread: :doc}, articles[id]) and
          match?(%ArticleBinding{article_id: ^id, thread: :doc}, bindings[id]) and
          bindings[id].community_id == site.id and
          match?(%ArticleLifecycle{article_id: ^id, thread: :doc}, states[id])
      end)

    if valid do
      {:ok, %{articles: Enum.map(ids, &Map.fetch!(articles, &1)), lifecycles: states}}
    else
      {:error, ErrorCat.lifecycle_not_found()}
    end
  end

  defp doc_resources(_, _, _), do: {:error, ErrorCat.gate_resource_mismatch()}

  defp load_doc_resources(site, ids, articles) do
    bindings =
      Repo.all(
        from(b in ArticleBinding,
          where: b.article_id in ^ids and b.community_id == ^site.id
        )
      )

    lifecycles = Repo.all(from(l in ArticleLifecycle, where: l.article_id in ^ids))

    doc_resources(site, ids, %{
      articles: Map.new(articles, &{&1.id, &1}),
      bindings: Map.new(bindings, &{&1.article_id, &1}),
      lifecycles: Map.new(lifecycles, &{&1.article_id, &1})
    })
  end

  defp doc_facts(site, ids) do
    public = Repo.all(from(p in ArticlePublic, where: p.article_id in ^ids, select: p.article_id))
    trash = CMS.Docs.Trash.memberships(site)
    trashed = Repo.all(from(t in trash, where: t.article_id in ^ids, select: t.article_id))

    reviews =
      Repo.all(
        from(r in ArticleReviewBlock,
          where:
            r.article_id in ^ids and is_nil(r.resolved_at) and
              (is_nil(r.community_id) or r.community_id == ^site.id),
          select: {r.article_id, r.community_id}
        )
      )
      |> Enum.group_by(&elem(&1, 0), fn
        {_, nil} -> "platform"
        {_, id} -> "community:#{id}"
      end)

    %{public: MapSet.new(public), trash: MapSet.new(trashed), reviews: reviews}
  end

  defp load_doc_site(actor, community, resource, mode) do
    memberships = CMS.Docs.Trash.memberships(community)

    with %Community{} = community <- Repo.get(Community, community.id),
         %Article{thread: :doc} = canonical <- site_article(resource.id, mode),
         %ArticleBinding{thread: :doc} <- site_binding(canonical.id, community.id, mode),
         canonical <- preload_article_author(canonical),
         {:ok, passport_scopes} <- community_passport_scopes(actor, community),
         {:ok, article_passport_scope} <- article_passport_scope(actor, canonical),
         %CommunityLifecycle{} = community_lifecycle <-
           site_community_lifecycle(community.id, mode),
         %ArticleLifecycle{} = doc_lifecycle <-
           site_article_lifecycle(canonical.id, mode),
         review_scope_keys <-
           Queries.article_review_scope_keys_for_article(canonical.id, community.id) do
      {:ok,
       %DocContext{
         doc: canonical,
         community: %{community | lifecycle: community_lifecycle},
         community_lifecycle: community_lifecycle,
         passport_global_scope: passport_scopes.global,
         community_passport_scope: passport_scopes.community,
         article_passport_scope: article_passport_scope,
         doc_lifecycle: doc_lifecycle,
         public_available?:
           Repo.exists?(from(p in ArticlePublic, where: p.article_id == ^canonical.id)),
         trashed?:
           Repo.exists?(
             from(t in memberships,
               where: t.article_id == ^canonical.id
             )
           ),
         review_scope_keys: review_scope_keys,
         review_restricted?: review_scope_keys != []
       }}
    else
      nil -> {:error, ErrorCat.lifecycle_not_found()}
      %Article{} -> {:error, ErrorCat.gate_resource_mismatch()}
      %ArticleBinding{} -> {:error, ErrorCat.gate_resource_mismatch()}
      {:error, _reason} = error -> error
    end
  end

  defp site_article(id, :locked), do: Queries.resource(Article, id)
  defp site_article(id, :snapshot), do: Queries.resource_snapshot(Article, id)

  defp site_binding(article_id, community_id, :locked) do
    Queries.article_binding(article_id, community_id)
  end

  defp site_binding(article_id, community_id, :snapshot) do
    Queries.article_binding_snapshot(article_id, community_id)
  end

  defp site_community_lifecycle(id, :locked), do: Queries.community_lifecycle(id)
  defp site_community_lifecycle(id, :snapshot), do: Queries.community_lifecycle_snapshot(id)

  defp site_article_lifecycle(id, :locked), do: Queries.article_lifecycle(id)
  defp site_article_lifecycle(id, :snapshot), do: Queries.article_lifecycle_snapshot(id)

  @doc """
  Loads the canonical Community lifecycle and builds its typed Access Context.

  The lifecycle row is acquired with the lock mode owned by `Load.Queries`.
  A missing lifecycle returns `lifecycle_not_found` instead of producing a
  partial context.

  ## Examples

      Load.Query.community(actor, community)
      #=> {:ok, %Context.Access.Community{}} | {:error, reason}
  """
  @spec community(term(), Community.t()) ::
          {:ok, CommunityContext.t()} | {:error, ErrorCat.error() | term()}
  def community(actor, %Community{} = community) do
    load_community(actor, community, :locked)
  end

  @doc "Loads Community policy facts without row locks in a read-only snapshot."
  def community_snapshot(actor, %Community{} = community) do
    load_community(actor, community, :snapshot)
  end

  defp load_community(actor, community, mode) do
    with %Community{} = community <- Repo.get(Community, community.id),
         {:ok, passport_scopes} <- community_passport_scopes(actor, community),
         %CommunityLifecycle{} = lifecycle <- site_community_lifecycle(community.id, mode) do
      {:ok,
       %CommunityContext{
         community: %{community | lifecycle: lifecycle},
         community_lifecycle: lifecycle,
         passport_global_scope: passport_scopes.global,
         community_passport_scope: passport_scopes.community
       }}
    else
      nil -> {:error, ErrorCat.lifecycle_not_found()}
      {:error, ErrorCat.error_pattern() = error} -> {:error, error}
      {:error, _reason} -> {:error, ErrorCat.permission_denied()}
    end
  end

  defp load_article_binding(article_id, community_id, mode) do
    case site_binding(article_id, community_id, mode) do
      %ArticleBinding{} = binding ->
        {:ok, binding}

      nil ->
        {:error, ErrorCat.lifecycle_not_found(%{missing: :article_binding})}
    end
  end

  defp community_passport_scopes(%User{} = actor, community) do
    with {:ok, global} <- GroupherServer.Passport.global_scope(actor),
         {:ok, scoped_community} <- CMS.Gate.PassportAccess.community_scope(actor, community) do
      {:ok, %{global: global, community: scoped_community}}
    else
      {:error, _reason} -> {:error, ErrorCat.permission_denied()}
    end
  end

  defp community_passport_scopes(_actor, _community) do
    {:ok, %{global: nil, community: nil}}
  end

  defp article_passport_scope(%User{} = actor, %Article{} = article) do
    CMS.Gate.PassportAccess.article_scope(actor, article)
  end

  defp article_passport_scope(_actor, _article), do: {:ok, nil}

  @doc """
  Reloads an Article or Doc and its authoritative lifecycle facts into a typed
  Access Context.

  The supplied Community, thread and resource identities must agree. Docs also
  require a branch, while unsupported threads and identity mismatches fail
  closed with a declared Gate error.
  """
  def article(
        actor,
        %Community{} = community,
        thread,
        %Article{thread: thread} = resource
      )
      when thread in @article_threads do
    article_in_community(actor, community, thread, resource)
  end

  def article(actor, %Community{} = community, :doc, %Article{thread: :doc} = resource) do
    doc_site(actor, community, resource)
  end

  def article(_actor, _community, _thread, _resource) do
    {:error, ErrorCat.gate_resource_mismatch()}
  end

  @doc "Loads a canonical Article and its owner/co-author scope without a Community binding."
  def article_author_management(actor, %Article{} = resource, mode) do
    with {%Article{thread: thread} = canonical, %ArticleLifecycle{} = article_lifecycle} <-
           article_author_facts(resource.id, mode),
         true <- thread in [:post, :blog, :changelog, :doc],
         canonical <- preload_article_author(canonical),
         {:ok, article_passport_scope} <- article_passport_scope(actor, canonical) do
      {:ok,
       %ArticleContext{
         article: canonical,
         community: nil,
         community_lifecycle: nil,
         article_lifecycle: article_lifecycle,
         article_passport_scope: article_passport_scope
       }}
    else
      {%Article{}, nil} -> {:error, ErrorCat.resource_not_found()}
      nil -> {:error, ErrorCat.resource_not_found()}
      false -> {:error, ErrorCat.gate_resource_mismatch()}
      {:error, _reason} = error -> error
    end
  end

  def article_author_management(_actor, _resource, _mode) do
    {:error, ErrorCat.gate_resource_mismatch()}
  end

  defp article_author_facts(id, :locked) do
    with %Article{} = article <- Queries.resource(Article, id) do
      {article, Queries.article_lifecycle(id)}
    end
  end

  defp article_author_facts(id, :snapshot) do
    Repo.one(
      from(article in Article,
        join: lifecycle in ArticleLifecycle,
        on: lifecycle.article_id == article.id,
        where: article.id == ^id,
        select: {article, lifecycle}
      )
    )
  end

  @doc "Loads an ordinary Article against an explicit ArticleBinding binding."
  def article_in_community(actor, community, thread, article, mode \\ :locked)

  def article_in_community(
        actor,
        %Community{} = community,
        thread,
        %Article{thread: thread} = resource,
        mode
      )
      when thread in @article_threads do
    with {:ok, {canonical, community, community_lifecycle, article_lifecycle}} <-
           ordinary_article_facts(resource.id, community.id, thread, mode),
         {:ok, scopes} <- access_scopes(actor, community, canonical) do
      review_scope_keys =
        Queries.article_review_scope_keys_for_article(canonical.id, community.id)

      {:ok,
       %ArticleContext{
         article: canonical,
         community: %{community | lifecycle: community_lifecycle},
         community_lifecycle: community_lifecycle,
         article_lifecycle: article_lifecycle,
         passport_global_scope: scopes.global,
         community_passport_scope: scopes.community,
         article_passport_scope: scopes.article,
         review_scope_keys: review_scope_keys,
         review_restricted?: review_scope_keys != []
       }}
    end
  end

  def article_in_community(
        actor,
        %Community{} = community,
        :doc,
        %Article{thread: :doc} = resource,
        mode
      ) do
    load_doc_site(actor, community, resource, mode)
  end

  def article_in_community(_actor, _community, _thread, _resource, _mode) do
    {:error, ErrorCat.gate_resource_mismatch()}
  end

  defp ordinary_article_facts(id, community_id, thread, :snapshot) do
    case Queries.article_access_snapshot(id, community_id) do
      {%Article{thread: ^thread} = article, community, ^thread, %CommunityLifecycle{} = cl,
       %ArticleLifecycle{} = al} ->
        {:ok, {article, community, cl, al}}

      {%Article{thread: ^thread}, _, nil, _, _} ->
        {:error, ErrorCat.lifecycle_not_found(%{missing: :article_binding})}

      {%Article{thread: actual}, _, binding, _, _} when actual != thread or binding != thread ->
        {:error, ErrorCat.gate_resource_mismatch()}

      _ ->
        {:error, ErrorCat.lifecycle_not_found()}
    end
  end

  defp ordinary_article_facts(id, community_id, thread, :locked) do
    with %Community{} = community <- Repo.get(Community, community_id),
         %Article{thread: ^thread} = article <- site_article(id, :locked),
         {:ok, %ArticleBinding{thread: ^thread}} <-
           load_article_binding(id, community_id, :locked),
         article <- preload_article_author(article),
         %CommunityLifecycle{} = cl <- site_community_lifecycle(community_id, :locked),
         %ArticleLifecycle{} = al <- site_article_lifecycle(id, :locked) do
      {:ok, {article, community, cl, al}}
    else
      nil -> {:error, ErrorCat.lifecycle_not_found()}
      %Article{} -> {:error, ErrorCat.gate_resource_mismatch()}
      {:ok, %ArticleBinding{}} -> {:error, ErrorCat.gate_resource_mismatch()}
      {:error, _reason} = error -> error
    end
  end

  defp access_scopes(%User{} = actor, community, article) do
    case CMS.Gate.PassportAccess.access_scopes(actor, community, article) do
      {:ok, scopes} -> {:ok, scopes}
      {:error, _reason} -> {:error, ErrorCat.permission_denied()}
    end
  end

  defp access_scopes(_actor, _community, _article) do
    {:ok, %{global: nil, community: nil, article: nil}}
  end

  @doc """
  Reloads a Comment together with its canonical parent and lifecycle facts.

  The returned context contains the Comment, parent Article or Doc, Community,
  and all lifecycle rows required by Comment policy evaluation. Any identity
  mismatch fails closed rather than authorizing from caller-supplied structs.
  """
  def comment(
        actor,
        %Community{} = community,
        thread,
        article,
        %Comment{} = comment,
        mode \\ :locked
      ) do
    with %Community{} = community <- Repo.get(Community, community.id),
         canonical when not is_nil(canonical) <- comment_resource(comment.id, mode),
         true <- same_comment_identity?(canonical, comment, article, community, thread),
         {:ok, parent_context} <- article_in_community(actor, community, thread, article, mode),
         %CommentLifecycle{} = comment_lifecycle <- comment_lifecycle(canonical.id, mode) do
      {:ok,
       %CommentContext{
         comment: canonical,
         comment_lifecycle: comment_lifecycle,
         public_readable?: public_comment_reachable?(canonical, parent_context, actor),
         comment_author_user_id: canonical.author_id,
         article: parent_resource(parent_context),
         article_lifecycle: parent_lifecycle(parent_context),
         article_author_user_id: article_author_user_id(parent_context),
         article_cat: article_cat(parent_context),
         community: parent_context.community,
         community_lifecycle: parent_context.community_lifecycle,
         passport_global_scope: parent_passport_scope(parent_context, :global),
         community_passport_scope: parent_passport_scope(parent_context, :community),
         article_passport_scope: parent_passport_scope(parent_context, :article)
       }}
    else
      nil -> {:error, ErrorCat.lifecycle_not_found()}
      false -> {:error, ErrorCat.gate_resource_mismatch()}
      {:error, _reason} = error -> error
    end
  end

  defp public_comment_reachable?(comment, parent, actor) do
    community = parent.community

    context =
      CMS.Gate.Context.Scope.Comment.for_thread(comment.thread, community_id: community.id)

    # 私有 Post 需要当前成员资格。作者及审核员的读取例外不能绕过写入阻断。
    viewer = if comment.thread == :post, do: actor

    query = CMS.Gate.scope(Comment, viewer, :read, context)
    query = where(query, [c], c.id == ^comment.id)

    if viewer do
      not parent.review_restricted? and
        Repo.exists?(
          from(c in query,
            where:
              not exists(
                from(b in CMS.Model.CommentReviewBlock,
                  where: b.comment_id == ^comment.id and is_nil(b.resolved_at),
                  select: 1
                )
              )
          )
        )
    else
      Repo.exists?(query)
    end
  end

  defp comment_resource(id, :locked), do: Queries.resource(Comment, id)
  defp comment_resource(id, :snapshot), do: Repo.get(Comment, id)

  defp comment_lifecycle(id, :locked), do: Queries.comment_lifecycle(id)
  defp comment_lifecycle(id, :snapshot), do: Repo.get_by(CommentLifecycle, comment_id: id)

  defp parent_resource(%ArticleContext{article: article}), do: article
  defp parent_resource(%DocContext{doc: doc}), do: doc

  defp parent_lifecycle(%ArticleContext{article_lifecycle: lifecycle}), do: lifecycle
  defp parent_lifecycle(%DocContext{doc_lifecycle: lifecycle}), do: lifecycle

  defp parent_passport_scope(%ArticleContext{passport_global_scope: scope}, :global), do: scope
  defp parent_passport_scope(%DocContext{passport_global_scope: scope}, :global), do: scope

  defp parent_passport_scope(%ArticleContext{community_passport_scope: scope}, :community) do
    scope
  end

  defp parent_passport_scope(%DocContext{community_passport_scope: scope}, :community), do: scope
  defp parent_passport_scope(%ArticleContext{article_passport_scope: scope}, :article), do: scope
  defp parent_passport_scope(%DocContext{article_passport_scope: scope}, :article), do: scope

  defp preload_article_author(resource), do: Repo.preload(resource, author: :user)

  defp article_author_user_id(parent_context) do
    case parent_resource(parent_context) do
      %{author: %{user_id: user_id}} -> user_id
      %{author: %{user: %{id: user_id}}} -> user_id
      _ -> nil
    end
  end

  defp article_cat(parent_context) do
    case parent_resource(parent_context) do
      %Article{id: article_id, thread: :post} ->
        case Repo.get(PostState, article_id) do
          %PostState{cat: cat} -> cat
          nil -> nil
        end

      resource ->
        Map.get(resource, :cat)
    end
  end

  defp same_comment_identity?(canonical, input, article, _community, thread) do
    canonical.thread == thread and canonical.article_id == article.id and canonical.id == input.id
  end
end
