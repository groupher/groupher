defmodule GroupherServer.CMS.FrontDesk.Article do
  @moduledoc """
  读取公开或管理模式的 Article 发布详情、列表摘要及可信内部身份。

  默认详情包含正文；`:identity` 只选择 ID、thread、绑定编号和请求社区。
  UUID 与公开路径共享 Gate Scope；UUID 直接按请求社区定位，不中转公开编号。

  Public reads accept a structured Article path and run the canonical Article
  Gate scope before returning the canonical Article with selected public fields.
  Internal identity reads require `mode: :internal`; an explicit Community adds
  the binding context needed for community-scoped resource reads.

  Business position:

      CMS.FrontDesk facade
        -> FrontDesk.Article
        -> ArticlePath parse + Community/ArticleBinding lookup
        -> Gate Scope or trusted internal identity read
        -> Article with selected content and request Community

  For example, a public caller uses `read(path, actor, mode: :public)`. A
  trusted context read uses `read(id, nil, mode: :internal, community: community)`.
  """

  import Ecto.Query, warn: false

  alias GroupherServer.{CMS, Repo}

  alias CMS.Articles.ErrorCat, as: ArticleErrorCat
  alias CMS.Review.SnapshotVersion
  alias CMS.Articles.WorkingCopy.Access, as: WorkingCopyAccess
  alias CMS.Communities.Enable
  alias CMS.FrontDesk.Community, as: CommunityFrontDesk
  alias CMS.Gate.Context.Scope.Article, as: ArticleScopeContext
  alias CMS.Gate.Context.Scope.Doc, as: DocScopeContext
  alias CMS.ArticlePath

  @doc "Builds the current resource path, including the required Doc slug."
  def url(%{community_slug: community, thread: thread} = target)
      when is_binary(community) and is_atom(thread) do
    identifier = Map.get(target, :inner_id) || Map.get(target, :article_id)

    if (is_integer(identifier) and identifier > 0) or
         (is_binary(identifier) and identifier != "") do
      base = "/#{community}/#{thread}/#{identifier}"

      if thread == :doc do
        slug = Map.get(target, :slug)
        base <> "/" <> if(is_binary(slug) and slug != "", do: URI.encode(slug), else: "doc")
      else
        base
      end
    end
  end

  def url(_), do: nil

  alias CMS.Model.{
    Article,
    ArticlePublicBody,
    Comment,
    Community,
    CommunityDashboard,
    ArticleSnapshot,
    ArticleSnapshotTag,
    ArticleWorkingCopy,
    ArticleBinding,
    ArticleLifecycle,
    ArticleSnapshotBlog,
    ArticleSnapshotChangelog,
    ArticleSnapshotDoc,
    ArticleSnapshotPost,
    PinnedArticle,
    PostState
  }

  alias Helper.ORM

  @doc """
  Reads one Article from a public path or a trusted internal ID.

  Public paths are parsed and authorized through Gate before an Article is
  returned. Stable ID reads require an explicit request Community, except
  identity-only trusted internal reads without one.

  ## Examples

      FrontDesk.Article.read(article_path, actor, mode: :public)
      FrontDesk.Article.read(article_id, nil, mode: :internal, community: community)
  """
  @spec read(ArticlePath.t() | String.t(), term(), keyword()) ::
          {:ok, struct()} | {:error, map()}
  def read(article_id, actor, opts) when is_binary(article_id) and is_list(opts) do
    case {Keyword.get(opts, :mode, :public), Keyword.get(opts, :community)} do
      {mode, %Community{} = community} when mode in [:public, :admin, :internal] ->
        read_by_id(article_id, actor, community, opts)

      {:internal, nil} when is_nil(actor) ->
        read_internal(article_id, opts)

      _ ->
        {:error, ArticleErrorCat.article_not_found("Article community context required")}
    end
  end

  def read(article_path, actor, opts) do
    case Keyword.get(opts, :mode, :public) do
      mode when mode in [:public, :admin] ->
        with {:ok, %{community: community, thread: thread, inner_id: inner_id}} <-
               ArticlePath.parse(article_path),
             {:ok, community} <-
               CommunityFrontDesk.read(
                 community,
                 actor,
                 Keyword.put(opts, :view, community_view(opts))
               ) do
          read_published(community, thread, inner_id, actor, opts)
        end

      _mode ->
        {:error, ArticleErrorCat.article_not_found("unsupported Article read mode")}
    end
  end

  defp community_view(opts) do
    case Keyword.get(opts, :view, :default) do
      :identity -> :dashboard
      _ -> :default
    end
  end

  @doc "读取发布列表摘要；mode 决定权限，返回字段与 ArticleLite 列表一致。"
  def read_lite(ref, actor, opts) do
    mode = Keyword.get(opts, :mode, :public)

    if mode in [:public, :admin] do
      with {:ok, article} <- read(ref, actor, Keyword.put(opts, :view, :identity)) do
        CMS.Articles.Pagination.lite_article(article, actor, mode)
      end
    else
      {:error, ArticleErrorCat.article_not_found("unsupported ArticleLite read mode")}
    end
  end

  @doc "Resolves the requested public Post and its Community for comment creation."
  def locate_post_for_comment(path, actor) do
    with {:ok, %{community: slug, thread: :post, inner_id: inner_id}} <- ArticlePath.parse(path),
         {:ok, community} <- CommunityFrontDesk.read(slug, actor, view: :dashboard),
         {:ok, :post} <- Enable.thread?(community, :post),
         {inner_id, ""} <- Integer.parse(to_string(inner_id)) do
      scope = CMS.Gate.scope(Article, actor, :read, ArticleScopeContext.public(:post))

      query =
        from([post, gate_article_binding: binding, gate_community: scoped] in scope,
          where: scoped.id == ^community.id and binding.inner_id == ^inner_id,
          select: post.id
        )

      case Repo.one(query) do
        nil -> {:error, ArticleErrorCat.article_not_found("article not found")}
        id -> {:ok, %Article{id: id, thread: :post, community: community, inner_id: inner_id}}
      end
    end
  end

  @doc """
  Loads a confirmed top-level Post Comment, its author and its current public parent.

  The result uses the request Community and its current binding. The caller
  reads article statistics separately. This path needs no article body or tags.

  ## Examples

      FrontDesk.Article.post_comment_result(post.id, community, comment.id, actor)
  """
  @spec post_comment_result(
          Ecto.UUID.t(),
          Community.t(),
          pos_integer(),
          GroupherServer.Accounts.Model.User.t()
        ) ::
          {:ok, {Comment.t(), Article.t()}} | {:error, term()}
  def post_comment_result(article_id, %Community{} = community, comment_id, actor) do
    scope = CMS.Gate.scope(Article, actor, :read, ArticleScopeContext.public(:post))

    query =
      from(
        [post, gate_article_binding: binding, gate_community: scoped, gate_article_public: head] in scope,
        left_join: dashboard in assoc(scoped, :dashboard),
        join: comment in Comment,
        on: comment.id == ^comment_id and comment.article_id == post.id,
        left_join: author in assoc(comment, :author),
        where: post.id == ^article_id and scoped.id == ^community.id,
        where: is_nil(comment.reply_to_comment_id),
        select:
          {post, binding.inner_id, scoped.slug, dashboard, head.title, head.digest, head.slug,
           comment, author}
      )

    case Repo.one(query) do
      {%Article{} = post, inner_id, community_slug, dashboard, title, digest, slug, comment,
       author} ->
        community = %{community | slug: community_slug, dashboard: dashboard}

        with {:ok, :post} <- Enable.thread?(community, :post),
             {:ok, comment} <- ORM.fill_meta(%{comment | author: author, reply_to_comment: nil}) do
          parent =
            %{
              post
              | community: community,
                inner_id: inner_id,
                title: title,
                digest: digest,
                slug: slug
            }

          {:ok, {comment, parent}}
        end

      nil ->
        {:error, ArticleErrorCat.article_not_found("article not found")}
    end
  end

  defp read_internal(article_id, opts) do
    case Keyword.get(opts, :view, :default) do
      :default ->
        ORM.find(Article, article_id, preload: internal_preload(opts))

      :identity ->
        case Repo.one(
               from(article in Article,
                 where: article.id == ^article_id,
                 select: struct(article, [:id, :thread])
               )
             ) do
          nil -> {:error, ArticleErrorCat.article_not_found("article not found")}
          article -> {:ok, article}
        end

      _ ->
        {:error, ArticleErrorCat.article_not_found("unsupported Article read view")}
    end
  end

  defp read_by_id(article_id, actor, community, opts) do
    with {:ok, _article_id} <- Ecto.UUID.cast(article_id) do
      case Keyword.get(opts, :mode, :public) do
        :internal when is_nil(actor) ->
          with {:ok, article} <- read_internal(article_id, opts),
               {:ok, binding} <- CMS.Articles.Bindings.get(article, community) do
            {:ok,
             article |> Map.put(:community, community) |> Map.put(:inner_id, binding.inner_id)}
          end

        mode when mode in [:public, :admin] ->
          read_published_id(article_id, actor, community, opts)

        _ ->
          {:error, ArticleErrorCat.article_not_found("unsupported Article read mode")}
      end
    else
      _ -> {:error, ArticleErrorCat.article_not_found("Article not found")}
    end
  end

  defp internal_preload(opts) do
    case Keyword.get(opts, :preload) do
      preload when is_list(preload) -> preload
      _ -> []
    end
  end

  @doc """
  Reads a public Article from its external ArticlePath coordinates.

  The caller must provide the already-resolved Community. This function still
  applies the matching Gate scope and returns `article_not_found` for an
  unavailable path; stable IDs alone do not grant public visibility.

  ## Examples

      FrontDesk.Article.read_published(community, :post, inner_id, actor, [])
  """
  @spec read_published(
          Community.t(),
          atom(),
          integer() | String.t(),
          term(),
          keyword()
        ) ::
          {:ok, Article.t()} | {:error, term()}
  def read_published(%Community{} = community, thread, inner_id, actor, opts) do
    community = Repo.preload(community, :dashboard)

    with {inner_id, ""} <- Integer.parse(to_string(inner_id)),
         {:ok, _thread} <- Enable.thread?(community, thread),
         {:ok, article} <- published_view(community, thread, inner_id, actor, opts) do
      {:ok, article}
    else
      nil -> {:error, ArticleErrorCat.article_not_found("article not found")}
      :error -> {:error, ArticleErrorCat.article_not_found("article not found")}
      {:error, _reason} = error -> error
    end
  end

  @doc "Reads the visible parent Article identity used to resolve a Comment."
  def comment_parent(community_ref, thread, article_ref, actor, opts) do
    with {:ok, community} <-
           CommunityFrontDesk.read(community_ref, actor, Keyword.put(opts, :view, :dashboard)),
         {:ok, query} <- comment_parent_scope(community, thread, article_ref, actor, opts) do
      case Repo.one(query) do
        %{id: id, inner_id: inner_id, projection_complete: true} ->
          {:ok, %Article{id: id, thread: thread, inner_id: inner_id, community: community}}

        %{projection_complete: false} ->
          {:error, :article_snapshot_projection_missing}

        nil ->
          {:error, ArticleErrorCat.article_not_found("article not found")}
      end
    else
      {:error, _reason} = error ->
        error

      _ ->
        {:error, ArticleErrorCat.article_not_found("article not found")}
    end
  end

  @doc "构造父文章身份查询，供同一 CMS FrontDesk 内组合评论身份读取；不执行 SQL。"
  def comment_parent_scope(%Community{} = community, thread, article_ref, actor, opts) do
    with {:ok, _thread} <- Enable.thread?(community, thread),
         {:ok, article_ref} <- comment_parent_ref(article_ref),
         %Ecto.Query{} = query <-
           stable_article_query(community, thread, article_ref, actor, opts) do
      {:ok, comment_parent_query(query, thread)}
    else
      {:error, _} = error -> error
      _ -> {:error, ArticleErrorCat.article_not_found("article not found")}
    end
  end

  defp comment_parent_ref({:id, id}) when is_binary(id), do: Ecto.UUID.cast(id)

  defp comment_parent_ref(inner_id) do
    case Integer.parse(to_string(inner_id)) do
      {number, ""} -> {:ok, number}
      _ -> :error
    end
  end

  defp comment_parent_query(query, thread) do
    query =
      from([article, gate_article_public: public] in query,
        join: snapshot in ArticleSnapshot,
        on: snapshot.article_id == article.id and snapshot.id == public.snapshot_id,
        join: body in ArticlePublicBody,
        on: body.article_id == article.id and body.snapshot_id == public.snapshot_id
      )

    case snapshot_extension_schema(thread) do
      schema when not is_nil(schema) ->
        from([article, gate_article_binding: binding] in query,
          select: %{
            id: article.id,
            thread: article.thread,
            inner_id: binding.inner_id,
            projection_complete:
              exists(
                from(extension in schema,
                  where: extension.snapshot_id == parent_as(:gate_article_public).snapshot_id,
                  select: 1
                )
              )
          }
        )

      nil ->
        from([article, gate_article_binding: binding] in query,
          select: %{
            id: article.id,
            thread: article.thread,
            inner_id: binding.inner_id,
            projection_complete: ^(thread == :ticket)
          }
        )
    end
  end

  defp published_view(community, thread, ref, actor, opts) do
    with %Ecto.Query{} = query <- stable_article_query(community, thread, ref, actor, opts) do
      case Keyword.get(opts, :view, :default) do
        :identity -> read_identity(comment_parent_query(query, thread), community)
        :default -> read_detail(query, community)
        _ -> {:error, ArticleErrorCat.article_not_found("unsupported Article read view")}
      end
    end
  end

  defp read_published_id(article_id, actor, community, opts) do
    view = Keyword.get(opts, :view, :default)

    if view in [:default, :identity] do
      queries =
        [:doc | CMS.Gate.Config.ordinary_article_threads()]
        |> Enum.map(fn thread ->
          case stable_article_query(community, thread, article_id, actor, opts) do
            %Ecto.Query{} = query ->
              if view == :identity do
                comment_parent_query(query, thread)
              else
                select(query, [article, gate_article_binding: binding], %{
                  id: article.id,
                  thread: article.thread,
                  inner_id: binding.inner_id,
                  projection_complete: true
                })
              end

            {:error, _} = error ->
              error
          end
        end)

      case Enum.find(queries, &match?({:error, _}, &1)) do
        nil ->
          [first | rest] = queries
          query = Enum.reduce(rest, first, fn next, acc -> union_all(acc, ^next) end)

          if view == :identity do
            query =
              from(identity in subquery(query),
                left_join: dashboard in CommunityDashboard,
                on: dashboard.community_id == ^community.id,
                select: {identity, dashboard}
              )

            case Repo.one(query) do
              {identity, dashboard} ->
                finish_identity(identity, %{community | dashboard: dashboard})

              nil ->
                finish_identity(nil, community)
            end
          else
            query =
              from(article in Article,
                join: visible in subquery(query),
                on: visible.id == article.id,
                join: binding in ArticleBinding,
                on: binding.article_id == article.id and binding.community_id == ^community.id,
                left_join: dashboard in CommunityDashboard,
                on: dashboard.community_id == binding.community_id,
                select: {article, binding, dashboard}
              )

            case Repo.one(query) do
              {article, binding, dashboard} ->
                finish_detail({article, binding}, %{community | dashboard: dashboard})

              nil ->
                finish_detail(nil, community)
            end
          end

        error ->
          error
      end
    else
      {:error, ArticleErrorCat.article_not_found("unsupported Article read view")}
    end
  end

  defp read_identity(query, community), do: finish_identity(Repo.one(query), community)

  defp finish_identity(
         %{id: id, thread: thread, inner_id: inner_id, projection_complete: true},
         community
       ) do
    with {:ok, _thread} <- Enable.thread?(community, thread) do
      {:ok, %Article{id: id, thread: thread, inner_id: inner_id, community: community}}
    end
  end

  defp finish_identity(%{projection_complete: false}, _community) do
    {:error, :article_snapshot_projection_missing}
  end

  defp finish_identity(nil, _community) do
    {:error, ArticleErrorCat.article_not_found("article not found")}
  end

  defp read_detail(query, community) do
    query
    |> select([article, gate_article_binding: binding], {article, binding})
    |> Repo.one()
    |> finish_detail(community)
  end

  defp finish_detail({article, binding}, community) do
    with {:ok, _thread} <- Enable.thread?(community, article.thread) do
      public_article(article, community, binding)
    end
  end

  defp finish_detail(nil, _community) do
    {:error, ArticleErrorCat.article_not_found("article not found")}
  end

  defp stable_article_query(community, thread, article_ref, actor, opts) do
    policy_mode =
      if Keyword.get(opts, :mode, :public) == :admin, do: :owner, else: :public

    context =
      if thread == :doc do
        DocScopeContext.public(policy_mode: policy_mode)
      else
        ArticleScopeContext.public(thread, policy_mode: policy_mode)
      end

    with %Ecto.Query{} = query <- CMS.Gate.scope(Article, actor, :read, context) do
      query =
        where(query, [gate_community: scoped_community], scoped_community.id == ^community.id)

      case article_ref do
        inner_id when is_integer(inner_id) ->
          where(query, [gate_article_binding: binding], binding.inner_id == ^inner_id)

        article_id when is_binary(article_id) ->
          where(query, [article, ...], article.id == ^article_id)
      end
    end
  end

  defp public_article(%Article{} = article, %Community{} = community, binding) do
    with {:ok, {public, snapshot}} <- CMS.Articles.Public.current(article.id) do
      article = Repo.preload(article, author: :user)

      with true <- not is_nil(binding),
           {:ok, asset_refs} <- CMS.Assets.content_refs(:snapshot, snapshot.id),
           {:ok, participants} <-
             CMS.ArticleStats.comment_participants(article.thread, article.id),
           {:ok, community_tags} <- CMS.Articles.Bindings.Tags.list(binding),
           article_tags <- snapshot_tags(snapshot.id),
           extension when is_map(extension) <- snapshot_extension(article.thread, snapshot.id),
           {:ok, lifecycle} <- lifecycle(article),
           {:ok, stored_body} <- CMS.Articles.Public.body(public) do
        body = Map.put(stored_body, :digest, public.digest)

        article =
          article
          |> Map.put(:snapshot_id, snapshot.id)
          |> Map.put(:inner_id, binding.inner_id)
          |> Map.put(:title, public.title)
          |> Map.put(:digest, public.digest)
          |> Map.put(:slug, public.slug)
          |> Map.put(:body, body)
          |> Map.put(:asset_refs, asset_refs)
          |> Map.put(:community, community)
          |> Map.put(:community_tags, community_tags)
          |> Map.put(:article_tags, article_tags)
          |> Map.put(:comments_participants, participants)
          |> Map.put(:published_at, public.published_at)
          |> Map.put(:inserted_at, public.published_at)
          |> Map.put(:updated_at, public.published_at)
          |> Map.put(:public_updated_at, public.updated_at)
          |> Map.put(:version, SnapshotVersion.from_id(snapshot.id))
          |> Map.put(:lifecycle, lifecycle)
          |> Map.put(:is_pinned, pinned?(binding.id))
          |> Map.merge(post_state(article))
          |> Map.merge(extension)

        {:ok, article}
      else
        false -> {:error, :article_binding_not_found}
        nil -> {:error, :article_snapshot_projection_missing}
        {:error, _reason} = error -> error
        _ -> {:error, :article_snapshot_projection_missing}
      end
    else
      _ -> {:error, ArticleErrorCat.article_not_found("article not found")}
    end
  end

  defp snapshot_tags(snapshot_id) do
    Repo.all(
      from(tag in CMS.Model.CommunityTag,
        join: assignment in ArticleSnapshotTag,
        on: assignment.tag_id == tag.id,
        where: assignment.snapshot_id == ^snapshot_id,
        order_by: [asc: tag.index, asc: tag.id]
      )
    )
  end

  defp snapshot_extension(thread, id) do
    case snapshot_extension_schema(thread) do
      nil when thread == :ticket -> %{}
      nil -> nil
      schema -> extension(schema, id)
    end
  end

  defp snapshot_extension_schema(:post), do: ArticleSnapshotPost
  defp snapshot_extension_schema(:blog), do: ArticleSnapshotBlog
  defp snapshot_extension_schema(:changelog), do: ArticleSnapshotChangelog
  defp snapshot_extension_schema(:doc), do: ArticleSnapshotDoc
  defp snapshot_extension_schema(_thread), do: nil

  defp extension(model, id) do
    case Repo.get_by(model, snapshot_id: id) do
      nil -> nil
      row -> Map.drop(Map.from_struct(row), [:__meta__, :snapshot_id, :inserted_at, :updated_at])
    end
  end

  defp post_state(%Article{thread: :post, id: id}) do
    case Repo.get(PostState, id) do
      %PostState{cat: cat} -> %{cat: cat}
      _ -> %{cat: nil}
    end
  end

  defp post_state(_), do: %{}

  defp lifecycle(%Article{id: article_id}) do
    case Repo.get_by(ArticleLifecycle, article_id: article_id) do
      %ArticleLifecycle{} = lifecycle -> {:ok, lifecycle}
      nil -> {:error, :article_snapshot_projection_missing}
    end
  end

  defp pinned?(binding_id) do
    case Repo.get_by(PinnedArticle, article_binding_id: binding_id) do
      nil -> false
      _ -> true
    end
  end

  @doc "Reads one explicitly selected Article Snapshot after community and edit admission checks."
  @spec read_snapshot(String.t(), String.t(), Community.t(), term(), keyword()) ::
          {:ok, ArticleSnapshot.t()} | {:error, term()}
  def read_snapshot(article_id, snapshot_id, %Community{} = community, actor, opts \\ []) do
    with {:ok, _article_id} <- Ecto.UUID.cast(article_id),
         {:ok, _snapshot_id} <- Ecto.UUID.cast(snapshot_id) do
      read_version(article_id, community, actor, opts, :snapshot, fn article ->
        CMS.Articles.snapshot(article, community, snapshot_id)
      end)
    else
      _ -> {:error, ArticleErrorCat.article_not_found("Article Snapshot not found")}
    end
  end

  @doc "Reads one explicitly selected Article WorkingCopy after community and edit admission checks."
  @spec read_working_copy(String.t(), String.t(), Community.t(), term(), keyword()) ::
          {:ok, ArticleWorkingCopy.t()} | {:error, term()}
  def read_working_copy(article_id, working_copy_id, %Community{} = community, actor, opts \\ []) do
    with {:ok, _article_id} <- Ecto.UUID.cast(article_id),
         {:ok, _working_copy_id} <- Ecto.UUID.cast(working_copy_id) do
      read_version(article_id, community, actor, opts, :working_copy, fn article ->
        CMS.Articles.working_copy(article, community, working_copy_id)
      end)
    else
      _ -> {:error, ArticleErrorCat.article_not_found("Article WorkingCopy not found")}
    end
  end

  defp read_version(article_id, community, actor, opts, kind, load_version) do
    case Keyword.get(opts, :mode, :admin) do
      :admin when not is_nil(actor) ->
        with {:ok, article} <- ORM.find(Article, article_id, preload: [author: :user]) do
          if kind == :working_copy and article.thread == :doc do
            Repo.transact(fn ->
              with {:ok, canonical} <-
                     CMS.Gate.check_working_copy_read_in_transaction(actor, article, community) do
                load_version.(canonical)
              end
            end)
          else
            with {:ok, canonical} <-
                   WorkingCopyAccess.access_check(actor, :edit, article, community) do
              load_version.(canonical)
            end
          end
        end

      :internal when is_nil(actor) ->
        with {:ok, article} <- ORM.find(Article, article_id),
             {:ok, version} <- load_version.(article) do
          {:ok, version}
        end

      _ ->
        {:error, ArticleErrorCat.article_not_found("Article version not found")}
    end
  end
end
