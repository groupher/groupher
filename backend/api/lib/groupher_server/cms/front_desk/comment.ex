defmodule GroupherServer.CMS.FrontDesk.Comment do
  @moduledoc """
  Resolves public Comment paths and trusted internal Comment views for the
  CMS FrontDesk facade.

  Ordinary public lookup follows the parent Article path and Comment Gate scope.
  `read_mentioned/3` resolves a persisted Comment endpoint through a bound parent
  path, or confirms an adjacent Community Mention edge when the parent has no binding.
  It then applies Comment's own Gate without opening the parent body or list.
  `:body` 和提及正文只返回编号与正文文档，不加载作者或组装互动状态。
  Stable Comment database IDs are accepted only in internal mode. `:article_context`
  is a trusted internal view used by command code that needs the Comment and
  its resolved Article context; it does not bypass write authorization.

  Business position:

      CMS.FrontDesk facade
        -> FrontDesk.Comment
        -> FrontDesk.Article / Community / Relation
      -> Comment Gate scope -> Repo -> Comment

  For example, public callers use `read(comment_path, actor, mode: :public)`;
  a command that already has a Comment ID may use
  `read(comment_id, mode: :internal, view: :article_context)`.
  """

  import Ecto.Query, warn: false
  alias GroupherServer.{CMS, Repo}
  alias CMS.{ErrorCat, ArticlePath}

  alias CMS.Comments.ErrorCat, as: CommentErrorCat
  alias CMS.FrontDesk.Relation
  alias CMS.FrontDesk.Article, as: ArticleFrontDesk
  alias CMS.FrontDesk.Community, as: CommunityFrontDesk
  alias CMS.Articles.ErrorCat, as: ArticleErrorCat
  alias CMS.Gate.Context.Scope.Comment, as: CommentScopeContext
  alias CMS.ArtimentMentions.MentionsGraph
  alias CMS.Model.Mentions.{Edge, Endpoint}
  alias CMS.Model.{Article, ArticleBinding, ArticlePublic, Comment, CommentBody, Community}
  alias Helper.{ORM, T}

  @doc "Builds a Comment URL from its parent's canonical resource path."
  def url(parent, comment_inner_id)
      when is_integer(comment_inner_id) and comment_inner_id > 0 do
    case CMS.FrontDesk.article_url(parent) do
      nil -> nil
      path -> path <> "#comment-#{comment_inner_id}"
    end
  end

  def url(_, _), do: nil

  @doc "Reads a selected Comment under a parent whose body may be unavailable."
  def read_mentioned(community_slug, %{type: :comment} = locator, actor)
      when is_binary(community_slug) do
    with {:ok, inner_id} <- parse_comment_inner_id(Map.get(locator, :comment_inner_id)),
         %Community{} = community <- Repo.get_by(Community, slug: community_slug),
         {:ok, [focus]} <-
           MentionsGraph.NodeStatus.resolve_locators(community, [locator]),
         {:comment, _, comment_id, _} <- focus.identity,
         endpoint_id when is_binary(endpoint_id) <- focus.endpoint_id,
         %Comment{} = candidate <- Repo.get(Comment, comment_id),
         true <- candidate.inner_id == inner_id,
         true <-
           reachable_community_comment?(endpoint_id, community.id, candidate.article_id),
         scope <- CommentScopeContext.mentioned_target(candidate.thread, community.id),
         %Ecto.Query{} = query <- CMS.Gate.scope(Comment, actor, :read, scope),
         {:ok, comment} <-
           load_body_comment(where(query, [comment], comment.id == ^comment_id), [:html]) do
      {:ok, Map.put(comment, :request_community_slug, community_slug)}
    else
      _ -> {:error, CommentErrorCat.not_exist("comment not found")}
    end
  end

  def read_mentioned(_, _, _), do: {:error, CommentErrorCat.not_exist("comment not found")}

  defp reachable_community_comment?(endpoint_id, community_id, article_id) do
    parent_bound_here? =
      Repo.exists?(
        from(binding in ArticleBinding,
          where: binding.article_id == ^article_id and binding.community_id == ^community_id
        )
      )

    parent_bound_here? or adjacent_edge_in_community?(endpoint_id, community_id)
  end

  defp adjacent_edge_in_community?(endpoint_id, community_id) do
    incoming =
      from(edge in Edge,
        join: other in Endpoint,
        on: other.id == edge.source_endpoint_id,
        left_join: parent in Endpoint,
        on: parent.id == other.parent_endpoint_id,
        join: binding in ArticleBinding,
        on:
          binding.article_id == fragment("COALESCE(?, ?)", other.article_id, parent.article_id) and
            binding.community_id == ^community_id,
        where: edge.target_endpoint_id == ^endpoint_id
      )

    outgoing =
      from(edge in Edge,
        join: other in Endpoint,
        on: other.id == edge.target_endpoint_id,
        left_join: parent in Endpoint,
        on: parent.id == other.parent_endpoint_id,
        join: binding in ArticleBinding,
        on:
          binding.article_id == fragment("COALESCE(?, ?)", other.article_id, parent.article_id) and
            binding.community_id == ^community_id,
        where: edge.source_endpoint_id == ^endpoint_id
      )

    Repo.exists?(incoming) or Repo.exists?(outgoing)
  end

  @doc "Reads one Comment from a structured public path."
  @spec read(map()) :: T.domain_res(Comment.t())
  def read(comment_path) when is_map(comment_path), do: read(comment_path, [])

  @doc """
  Reads a Comment by stable ID in internal mode, or a structured path with explicit options.

  A stable ID is accepted only with `mode: :internal`; a structured public path
  is Gate-scoped and may choose a named public view.

  ## Examples

      FrontDesk.Comment.read(comment_id, mode: :internal, view: :article_context)
      FrontDesk.Comment.read(comment_path, mode: :public, view: :default)
  """
  @spec read(integer(), keyword()) :: T.domain_res(Comment.t() | map())
  def read(comment_id, opts) when is_integer(comment_id) and is_list(opts) do
    case {Keyword.get(opts, :mode, :public), Keyword.get(opts, :view, :default)} do
      {:internal, :article_context} -> full(comment_id)
      {:internal, :default} -> load_internal(comment_id)
      _ -> {:error, CommentErrorCat.not_exist("comment not found")}
    end
  end

  def read(comment_id, opts) when is_binary(comment_id) and is_list(opts) do
    case Integer.parse(comment_id) do
      {parsed_id, ""} when parsed_id > 0 -> read(parsed_id, opts)
      _ -> {:error, CommentErrorCat.not_exist("comment not found")}
    end
  end

  @spec read(map(), keyword()) :: T.domain_res(Comment.t() | map())
  def read(comment_path, opts) when is_map(comment_path) and is_list(opts) do
    read(comment_path, nil, opts)
  end

  @doc """
  Reads a Comment path with the actor, or a Comment beneath an Article path.

  ## Examples

      FrontDesk.Comment.read(comment_path, actor, mode: :public)
  """
  @spec read(map(), term(), keyword()) :: T.domain_res(Comment.t() | map())
  def read(%{article: _} = comment_path, actor, opts) when is_list(opts) do
    case Keyword.get(opts, :mode, :public) do
      mode when mode in [:public, :admin] ->
        with {:ok, article_path, inner_id} <- parse_comment_path(comment_path) do
          read(article_path, inner_id, actor, opts)
        end

      _mode ->
        {:error, CommentErrorCat.not_exist("unsupported Comment read mode")}
    end
  end

  @spec read(map(), integer() | String.t(), keyword()) :: T.domain_res(Comment.t() | map())
  def read(article_path, inner_id, opts) when is_map(article_path) and is_list(opts) do
    read(article_path, inner_id, nil, opts)
  end

  defp load_internal(comment_id) do
    with {:ok, comment} <- ORM.find(Comment, comment_id, preload: :author) do
      ORM.fill_meta(comment)
    end
  end

  @doc """
  Reads a Comment beneath an Article path after the parent and Comment Gate checks.

  ## Examples

      FrontDesk.Comment.read(article_path, comment_inner_id, actor, mode: :public)
  """
  @spec read(map(), integer() | String.t(), term(), keyword()) ::
          T.domain_res(Comment.t() | map())
  def read(article_path, inner_id, actor, opts) do
    view = Keyword.get(opts, :view, :default)

    with {:ok, %{community: community, thread: thread, inner_id: article_inner_id}} <-
           ArticlePath.parse(article_path),
         {:ok, inner_id} <- parse_comment_inner_id(inner_id) do
      read_public(view, community, thread, article_inner_id, inner_id, actor, opts)
    end
  end

  defp read_public(:identity, community_ref, thread, article_inner_id, inner_id, actor, opts) do
    with {:ok, community} <-
           CommunityFrontDesk.read(community_ref, actor, Keyword.put(opts, :view, :dashboard)),
         {:ok, parent} <-
           ArticleFrontDesk.comment_parent_scope(community, thread, article_inner_id, actor, opts),
         %Ecto.Query{} = comments <-
           CMS.Gate.scope(
             Comment,
             actor,
             :read,
             CommentScopeContext.for_thread(thread, community_id: community.id)
           ) do
      comments =
        from([comment, gate_community: scoped] in comments,
          where:
            comment.inner_id == ^inner_id and comment.thread == ^thread and
              scoped.id == ^community.id,
          select: %{id: comment.id, article_id: comment.article_id}
        )

      query =
        from(parent in subquery(parent),
          left_join: comment in subquery(comments),
          on: comment.article_id == parent.id,
          select: %{
            article_id: parent.id,
            thread: parent.thread,
            projection_complete: parent.projection_complete,
            comment_id: comment.id
          }
        )

      case Repo.one(query) do
        nil ->
          {:error, ArticleErrorCat.article_not_found("article not found")}

        %{projection_complete: false} ->
          {:error, :article_snapshot_projection_missing}

        %{comment_id: nil} ->
          {:error, CommentErrorCat.not_exist("comment not found")}

        target ->
          {:ok, target |> Map.delete(:projection_complete) |> Map.put(:community, community)}
      end
    end
  end

  defp read_public(view, community, thread, article_inner_id, inner_id, actor, opts)
       when view in [:default, :body] do
    with {:ok, article} <-
           CMS.FrontDesk.Article.comment_parent(
             community,
             thread,
             article_inner_id,
             actor,
             Keyword.delete(opts, :view)
           ),
         %Ecto.Query{} = query <- stable_comment_query(article, thread, inner_id, actor) do
      public_view(view, query, article, community)
    end
  end

  defp read_public(_view, _community, _thread, _article_inner_id, _inner_id, _actor, _opts) do
    {:error, CommentErrorCat.not_exist("unsupported Comment read view")}
  end

  defp public_view(:body, query, _article, community_slug) do
    with {:ok, comment} <- load_body_comment(query, [:json, :version]) do
      {:ok, Map.put(comment, :request_community_slug, community_slug)}
    end
  end

  defp public_view(:default, query, article, community_slug) do
    with {:ok, comment} <- load_public_comment(query) do
      ORM.fill_meta(%{
        comment
        | request_community_slug: community_slug,
          request_community_id: article.community.id
      })
    end
  end

  defp load_body_comment(query, fields) do
    query =
      from(comment in query,
        join: body in CommentBody,
        on: body.comment_id == comment.id,
        select: %{inner_id: comment.inner_id, body: struct(body, ^fields)}
      )

    case Repo.one(query) do
      nil ->
        {:error, CommentErrorCat.not_exist("comment not found")}

      content ->
        body = %{content.body | project_selection: fields}
        {:ok, %{inner_id: content.inner_id, body: body, request_community_slug: nil}}
    end
  end

  defp load_public_comment(query) do
    query =
      from(comment in query,
        left_join: author in assoc(comment, :author),
        left_join: body in assoc(comment, :body),
        preload: [author: author, body: body]
      )

    case Repo.one(query) do
      %Comment{body: %CommentBody{} = body} = comment ->
        {:ok, %{comment | body: %{body | project_selection: :full}}}

      %Comment{} = comment ->
        {:ok, comment}

      nil ->
        {:error, CommentErrorCat.not_exist("comment not found")}
    end
  end

  defp stable_comment_query(article, thread, inner_id, actor) do
    scope_context = CommentScopeContext.for_thread(thread, community_id: article.community.id)

    case CMS.Gate.scope(Comment, actor, :read, scope_context) do
      %Ecto.Query{} = query when thread == :doc ->
        where(
          query,
          [comment, gate_community: community],
          comment.article_id == ^article.id and comment.inner_id == ^inner_id and
            comment.thread == ^thread and
            community.id == ^article.community.id
        )

      %Ecto.Query{} = query ->
        where(
          query,
          [comment, gate_community: community],
          comment.article_id == ^article.id and comment.inner_id == ^inner_id and
            comment.thread == ^thread and community.id == ^article.community.id
        )

      {:error, _reason} = error ->
        error
    end
  end

  @doc "Returns the parent Article and author information for one Comment."
  @spec full(integer()) :: T.domain_res(T.article_info())
  def full(comment_id) do
    query =
      from(comment in Comment,
        where: comment.id == ^comment_id,
        preload: [article: [author: :user]]
      )

    with {:ok, comment} <- Repo.one(query) |> comment_done(),
         {:ok, thread} <- Relation.thread_of(comment) do
      extract_article_info(thread, comment.article)
    end
  end

  defp parse_comment_inner_id(value) when is_integer(value) and value >= 0, do: {:ok, value}

  defp parse_comment_inner_id(value) when is_binary(value) do
    case Integer.parse(value) do
      {int, ""} when int >= 0 -> {:ok, int}
      _ -> {:error, CommentErrorCat.not_exist("comment not found")}
    end
  end

  defp parse_comment_inner_id(_), do: {:error, CommentErrorCat.not_exist("comment not found")}

  defp parse_comment_path(%{article: article_path, inner_id: inner_id}) do
    {:ok, article_path, inner_id}
  end

  defp parse_comment_path(_), do: {:error, CommentErrorCat.not_exist("comment not found")}

  defp extract_article_info(thread, %Article{} = article) do
    public = Repo.get(ArticlePublic, article.id)
    article_author = article.author.user
    article_info = %{title: public && public.title, id: article.id}

    author_info = %{
      id: article_author.id,
      login: article_author.login,
      nickname: article_author.nickname
    }

    {:ok, %{thread: thread, article: article_info, author: author_info}}
  end

  defp extract_article_info(thread, article) do
    with {:ok, article_with_author} <- Repo.preload(article, author: :user) |> done(),
         article_author <- get_in(article_with_author, [:author, :user]) do
      article_info = %{title: article.title, id: article.id}

      author_info = %{
        id: article_author.id,
        login: article_author.login,
        nickname: article_author.nickname
      }

      {:ok, %{thread: thread, article: article_info, author: author_info}}
    end
  end

  defp done(nil), do: {:error, ErrorCat.custom(%{reason: :not_exist})}
  defp done(result), do: {:ok, result}

  defp comment_done(nil), do: {:error, CommentErrorCat.not_exist("comment not found")}
  defp comment_done(result), do: {:ok, result}
end
