defmodule GroupherServer.CMS.Gate.Scope.Article do
  @moduledoc """
  Builds complete public Article and Doc visibility into one query.

  Business position:

      Article query
        -> Gate Scope
        -> Lifecycle state + active review facts
        -> public Article or Doc boundary

  Ordinary Article visibility is evaluated from Lifecycle and active
  `ArticleReviewBlock` rows. `ArticleBinding` carries the community
  relationship only; `ArticlePublic` identifies the selected public head.
  Public Doc visibility additionally requires a page in the row's Community
  public tree and a body matching the selected ArticlePublic head. Management
  and Insights keep their independent policy modes and shared Lifecycle rules.
  """

  import Ecto.Query, warn: false

  alias GroupherServer.{Accounts, CMS, Passport}
  alias Passport.GateAction, as: Action

  alias Accounts.Model.User
  alias CMS.Gate.Context.Scope.Article, as: ArticleContext
  alias CMS.Gate.Context.Scope.Doc, as: DocContext
  alias CMS.Gate.ErrorCat
  alias CMS.Gate.Scope.{ArticleSchema, CommunityChain, Policy}

  alias CMS.Model.{
    ArticleBindingTrash,
    ArticleLifecycle,
    ArticlePublic,
    ArticlePublicBody,
    ArticleWorkingCopy,
    Author,
    ArticleReviewBlock,
    DocsTreeNode
  }

  @behaviour Policy

  @public_lifecycle_states [:published, :archived]
  @draft_lifecycle_states [:draft, :published, :archived]
  @actions [:read, :read_draft, :list, :read_insights]
  @management_policy_modes [
    :owner,
    :admin_management,
    :operations,
    :insights_management
  ]

  @doc "Compiles Article or Doc visibility predicates into an Ecto query."
  @spec scope(Ecto.Query.t(), term(), atom(), ArticleContext.t() | DocContext.t()) ::
          Ecto.Query.t() | {:error, ErrorCat.error()}
  @impl Policy
  def scope(%Ecto.Query{} = query, actor, action, context)
      when (is_struct(context, ArticleContext) or is_struct(context, DocContext)) and
             action in @actions do
    scope_with_review_policy(query, actor, action, context)
  end

  def scope(_query, _actor, _action, _context), do: {:error, ErrorCat.scope_context_missing()}

  @doc false
  def scope_with_review_policy(%Ecto.Query{} = query, actor, action, context)
      when (is_struct(context, ArticleContext) or is_struct(context, DocContext)) and
             action in @actions do
    with {:ok, thread} <- resolve_thread(query, context),
         {:ok, policy_mode} <- policy_mode(context, action),
         {:ok, stage} <- stage(context, action),
         %Ecto.Query{} = query <- base_scope(query, thread, policy_mode),
         query = visibility_scope(query, thread, actor),
         {:ok, query} <- apply_stage(query, stage, actor, policy_mode, context),
         {:ok, query} <- apply_actor_policy(query, actor, policy_mode, context) do
      query
    end
  end

  def scope_with_review_policy(_query, _actor, _action, _context) do
    {:error, ErrorCat.scope_context_missing()}
  end

  @doc false
  def public_identity(%Ecto.Query{} = query, thread)
      when thread in [:post, :blog, :changelog, :ticket] do
    context = %ArticleContext{thread: thread, stage: :public, policy_mode: :public}

    with %Ecto.Query{} = scoped <- base_scope(query, thread, :public),
         {:ok, scoped} <-
           apply_stage(visibility_scope(scoped, thread, nil), :public, nil, :public, context) do
      scoped
    end
  end

  defp visibility_scope(query, :post, %User{type: :registered, id: user_id}) do
    communities =
      from(admin in CMS.Model.CommunityAdmin,
        where: admin.user_id == ^user_id,
        select: admin.community_id
      )

    from(article in query,
      where:
        article.visibility == :public or
          (article.visibility_community_id == as(:gate_community).id and
             article.visibility_community_id in subquery(communities))
    )
  end

  defp visibility_scope(query, :post, _actor) do
    where(query, [article], article.visibility == :public)
  end

  defp visibility_scope(query, _thread, _actor), do: query

  defp base_scope(query, :doc, policy_mode) do
    with %Ecto.Query{} = query <- CommunityChain.article(query, policy_mode) do
      doc_lifecycle_scope(query)
    end
  end

  defp base_scope(query, thread, policy_mode) do
    with %Ecto.Query{} = query <- CommunityChain.article(query, policy_mode) do
      lifecycle_scope(query, thread)
    end
  end

  defp policy_mode(%ArticleContext{policy_mode: mode}, :read_draft)
       when mode in @management_policy_modes do
    {:ok, mode}
  end

  defp policy_mode(%DocContext{policy_mode: mode}, :read_draft)
       when mode in @management_policy_modes do
    {:ok, mode}
  end

  defp policy_mode(%ArticleContext{policy_mode: :insights_management}, :read_insights) do
    {:ok, :insights_management}
  end

  defp policy_mode(%DocContext{policy_mode: :insights_management}, :read_insights) do
    {:ok, :insights_management}
  end

  defp policy_mode(%ArticleContext{policy_mode: :insights_management}, _action) do
    {:error, ErrorCat.scope_policy_actor_mismatch()}
  end

  defp policy_mode(%DocContext{policy_mode: :insights_management}, _action) do
    {:error, ErrorCat.scope_policy_actor_mismatch()}
  end

  defp policy_mode(%ArticleContext{}, :read_insights) do
    {:error, ErrorCat.scope_policy_actor_mismatch()}
  end

  defp policy_mode(%DocContext{}, :read_insights) do
    {:error, ErrorCat.scope_policy_actor_mismatch()}
  end

  defp policy_mode(%ArticleContext{policy_mode: mode}, _action)
       when mode in [:public | @management_policy_modes] do
    {:ok, mode}
  end

  defp policy_mode(%DocContext{policy_mode: mode}, _action)
       when mode in [:public | @management_policy_modes] do
    {:ok, mode}
  end

  defp policy_mode(_context, _action), do: {:error, ErrorCat.scope_context_missing()}

  defp stage(%ArticleContext{stage: :draft}, :read_draft), do: {:ok, :draft}
  defp stage(%DocContext{stage: :draft}, :read_draft), do: {:ok, :draft}
  defp stage(%ArticleContext{}, :read_draft), do: {:error, ErrorCat.scope_context_missing()}
  defp stage(%DocContext{}, :read_draft), do: {:error, ErrorCat.scope_context_missing()}

  defp stage(%ArticleContext{policy_mode: :insights_management, stage: :public}, :read_insights) do
    {:ok, :public}
  end

  defp stage(%ArticleContext{policy_mode: :insights_management}, :read_insights) do
    {:error, ErrorCat.scope_context_missing()}
  end

  defp stage(%DocContext{policy_mode: :insights_management, stage: :public}, :read_insights) do
    {:ok, :public}
  end

  defp stage(%DocContext{policy_mode: :insights_management}, :read_insights) do
    {:error, ErrorCat.scope_context_missing()}
  end

  defp stage(%ArticleContext{stage: stage}, _action) when stage in [:public, :draft] do
    {:ok, stage}
  end

  defp stage(%DocContext{stage: stage}, _action) when stage in [:public, :draft] do
    {:ok, stage}
  end

  defp stage(_context, _action), do: {:error, ErrorCat.scope_context_missing()}

  defp apply_stage(query, :public, actor, policy_mode, context) do
    query =
      query
      |> public_binding_trash_scope(policy_mode, context)
      |> public_binding_scope(actor, context)

    query = public_head_scope(query, context, actor)

    query =
      from([article, ...] in query,
        where: as(:gate_article_lifecycle).state in ^@public_lifecycle_states
      )

    {:ok,
     query
     |> public_article(actor, context)
     |> doc_public_read_scope(policy_mode, context)}
  end

  defp apply_stage(_query, :draft, _actor, :public, _context) do
    {:error, ErrorCat.scope_policy_actor_mismatch()}
  end

  defp apply_stage(query, :draft, _actor, _policy_mode, context) do
    {:ok,
     query
     |> draft_head_scope(context)
     |> where([_article, ...], as(:gate_article_lifecycle).state in ^@draft_lifecycle_states)}
  end

  # Read admission only: Public/Body alignment does not guarantee Snapshot metadata
  # or its typed extension can be loaded. FrontDesk.Article owns
  # those failures; PublicReadReport diagnoses them independently of Scope.
  # Depends on the publish tree retaining community_id/stage/type/doc_id semantics
  # and the unique public page (community_id, stage, doc_id) index. Queue cutovers
  # must preserve this contract; EXISTS keeps membership out of consumer joins.
  defp doc_public_read_scope(query, :public, %DocContext{}) do
    from([_article, ...] in query,
      where:
        exists(
          from(node in DocsTreeNode,
            where:
              node.community_id == parent_as(:gate_community).id and
                node.doc_id == parent_as(:gate_article_lifecycle).article_id and
                node.stage == :public and node.type == :page,
            select: 1
          )
        ),
      where:
        exists(
          from(body in ArticlePublicBody,
            where:
              body.article_id == parent_as(:gate_article_public).article_id and
                body.snapshot_id == parent_as(:gate_article_public).snapshot_id,
            select: 1
          )
        )
    )
  end

  # Other threads and management/insights deliberately retain their own policies.
  defp doc_public_read_scope(query, _policy_mode, _context), do: query

  # Binding Trash is a per-Community public visibility fact for ordinary
  # non-Doc Articles. Doc visibility is owned by the public Tree instead.
  defp public_binding_trash_scope(
         query,
         :public,
         %ArticleContext{thread: thread}
       )
       when thread != :doc do
    from([gate_article_binding: binding, gate_community: community] in query,
      where:
        not exists(
          from(trash in ArticleBindingTrash,
            where:
              trash.binding_id == parent_as(:gate_article_binding).id and
                trash.community_id == parent_as(:gate_community).id,
            select: 1
          )
        )
    )
  end

  defp public_binding_trash_scope(query, _policy_mode, _context), do: query

  defp public_binding_scope(query, actor, %DocContext{}) do
    public_binding_scope(
      query,
      actor,
      %ArticleContext{thread: :doc, stage: :public, policy_mode: :public}
    )
  end

  defp public_binding_scope(query, %User{id: user_id}, %ArticleContext{}) do
    author_ids = from(author in Author, where: author.user_id == ^user_id, select: author.id)
    {platform_read?, community_read?} = review_access_predicates(user_id)

    from([article, ...] in query,
      where:
        article.author_id in subquery(author_ids) or
          ((not exists(
              from(restriction in ArticleReviewBlock,
                where:
                  restriction.article_id == parent_as(:gate_article_lifecycle).article_id and
                    is_nil(restriction.community_id) and is_nil(restriction.resolved_at),
                select: 1
              )
            ) or exists(subquery(platform_read?))) and
             (not exists(
                from(restriction in ArticleReviewBlock,
                  where:
                    restriction.article_id == parent_as(:gate_article_lifecycle).article_id and
                      restriction.community_id == parent_as(:gate_community).id and
                      is_nil(restriction.resolved_at),
                  select: 1
                )
              ) or exists(subquery(platform_read?)) or
                exists(subquery(community_read?))))
    )
  end

  defp public_binding_scope(query, _actor, _context) do
    from([_article, ...] in query,
      where:
        not exists(
          from(restriction in ArticleReviewBlock,
            where:
              restriction.article_id == parent_as(:gate_article_lifecycle).article_id and
                is_nil(restriction.resolved_at) and
                (is_nil(restriction.community_id) or
                   restriction.community_id == parent_as(:gate_community).id),
            select: 1
          )
        )
    )
  end

  defp review_access_predicates(user_id) do
    with {:ok, platform_read?} <-
           CMS.Gate.PassportAccess.Store.action_predicate(
             user_id,
             :global,
             Action.review_platform_read()
           ),
         {:ok, community_read?} <-
           CMS.Gate.PassportAccess.Store.action_predicate(
             user_id,
             {:community_binding, :gate_community},
             Action.review_read()
           ) do
      {platform_read?, community_read?}
    else
      _ -> {denied_action_query(), denied_action_query()}
    end
  end

  defp denied_action_query do
    from(passport in GroupherServer.Passport.Model.GlobalPassport, where: false, select: 1)
  end

  defp apply_actor_policy(query, :public, :public, _context), do: {:ok, query}
  defp apply_actor_policy(query, _actor, :public, _context), do: {:ok, query}

  defp apply_actor_policy(query, actor, :insights_management, %{
         passport_granted_community_slugs: slugs,
         insights_range: range
       }) do
    case CommunityChain.insights_actor(query, actor, slugs, range) do
      %Ecto.Query{} = scoped -> {:ok, scoped}
      {:error, reason} -> {:error, reason}
    end
  end

  defp apply_actor_policy(query, actor, policy_mode, _context)
       when policy_mode in [:owner, :admin_management, :operations] do
    case CommunityChain.community_actor(query, policy_mode, actor) do
      %Ecto.Query{} = scoped -> {:ok, scoped}
      {:error, reason} -> {:error, reason}
    end
  end

  defp lifecycle_scope(query, thread) do
    from(article in query,
      join: lifecycle in ArticleLifecycle,
      as: :gate_article_lifecycle,
      on: lifecycle.article_id == article.id,
      where: article.thread == ^thread
    )
  end

  defp doc_lifecycle_scope(query) do
    from(article in query,
      join: lifecycle in ArticleLifecycle,
      as: :gate_article_lifecycle,
      on: lifecycle.article_id == article.id,
      where: article.thread == ^:doc
    )
  end

  defp resolve_thread(%Ecto.Query{from: %{source: {_source, schema}}}, %{thread: thread}) do
    with {:ok, expected_schema} <- ArticleSchema.fetch(thread),
         true <- expected_schema == schema do
      {:ok, thread}
    else
      _ -> {:error, ErrorCat.scope_root_mismatch()}
    end
  end

  defp resolve_thread(%Ecto.Query{from: %{source: {_source, schema}}}, %DocContext{}) do
    with {:ok, expected_schema} <- ArticleSchema.fetch(:doc),
         true <- expected_schema == schema do
      {:ok, :doc}
    else
      _ -> {:error, ErrorCat.scope_root_mismatch()}
    end
  end

  defp resolve_thread(%Ecto.Query{from: %{source: {_source, schema}}}, _context) do
    ArticleSchema.thread_for(schema)
  end

  defp public_article(query, actor, %DocContext{}) do
    public_article(
      query,
      actor,
      %ArticleContext{thread: :doc, stage: :public, policy_mode: :public}
    )
  end

  defp public_article(query, %User{id: user_id}, %ArticleContext{}) do
    author_ids = from(author in Author, where: author.user_id == ^user_id, select: author.id)
    {platform_read?, community_read?} = review_access_predicates(user_id)

    from(article in query,
      where:
        article.author_id in subquery(author_ids) or
          ((not exists(
              from(restriction in ArticleReviewBlock,
                where:
                  restriction.article_id == parent_as(:gate_article_lifecycle).article_id and
                    is_nil(restriction.community_id) and is_nil(restriction.resolved_at),
                select: 1
              )
            ) or exists(subquery(platform_read?))) and
             (not exists(
                from(restriction in ArticleReviewBlock,
                  where:
                    restriction.article_id == parent_as(:gate_article_lifecycle).article_id and
                      restriction.community_id == parent_as(:gate_community).id and
                      is_nil(restriction.resolved_at),
                  select: 1
                )
              ) or exists(subquery(platform_read?)) or exists(subquery(community_read?))))
    )
  end

  defp public_article(query, _actor, %ArticleContext{}) do
    from(article in query,
      where:
        not exists(
          from(restriction in ArticleReviewBlock,
            where:
              restriction.article_id == parent_as(:gate_article_lifecycle).article_id and
                is_nil(restriction.community_id) and is_nil(restriction.resolved_at),
            select: 1
          )
        ) and
          not exists(
            from(restriction in ArticleReviewBlock,
              where:
                restriction.article_id == parent_as(:gate_article_lifecycle).article_id and
                  restriction.community_id == parent_as(:gate_community).id and
                  is_nil(restriction.resolved_at),
              select: 1
            )
          )
    )
  end

  defp public_head_scope(query, %DocContext{}, actor) do
    public_head_scope(
      query,
      %ArticleContext{thread: :doc, stage: :public, policy_mode: :public},
      actor
    )
  end

  defp public_head_scope(query, %ArticleContext{}, _actor) do
    from(article in query,
      join: public in ArticlePublic,
      as: :gate_article_public,
      on: public.article_id == article.id
    )
  end

  defp draft_head_scope(query, %ArticleContext{}) do
    from(article in query,
      join: work in ArticleWorkingCopy,
      as: :gate_article_working_copy,
      on:
        work.article_id == article.id and work.scope_type == :default and
          work.scope_id == article.id
    )
  end

  defp draft_head_scope(query, %DocContext{}) do
    draft_head_scope(query, %ArticleContext{
      thread: :doc,
      stage: :draft,
      policy_mode: :owner
    })
  end
end
