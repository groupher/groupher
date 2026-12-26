defmodule GroupherServer.CMS.SearchArtiments.Documents do
  @moduledoc """
  对受信任的逻辑实例分批枚举完整键和读取内容。CMS 核对实例指向的物理绑定、父文和社区。
  调用方提供逻辑实例。本阶段只返回来源状态及选版凭据，权威修订由来源事务另行核验。

      实例 -> 绑定与 Lifecycle -> Gate -> FrontDesk.project -> 文档
  """

  import Ecto.Query
  alias GroupherServer.{CMS, Repo, Search}
  alias CMS.Communities.Enable
  alias CMS.Gate.Context.Scope.Article, as: ArticleContext
  alias CMS.Gate.Context.Scope.Comment, as: CommentContext
  alias CMS.Gate.Context.Scope.Doc, as: DocContext

  alias CMS.Model.{
    Article,
    ArticleBinding,
    ArticleLifecycle,
    ArticlePublic,
    ArticlePublicBody,
    ArticleSnapshot,
    ArticleSnapshotPost,
    ArticleSnapshotDoc,
    ArticleSnapshotBlog,
    ArticleSnapshotChangelog,
    Comment,
    CommentBody,
    CommentLifecycle,
    Community
  }

  @threads [:post, :blog, :changelog, :doc]
  @max_size 100
  @max_id 9_223_372_036_854_775_807
  @article_fields [:identity, :community, :snapshot_id, :title, :plain_text]
  @comment_fields [:identity, :version, :body_hash, :plain_text]

  @doc "同一绑定先取文章，再按评论 ID 数值升序续取。空页表示结束。"
  def scan_keys(%{scope_ref: ref, limit: size, after: cursor}, %Search.Ctx{} = ctx)
      when size in 1..@max_size do
    with {:ok, scopes} <- scopes([ref], ctx),
         scope = Map.fetch!(scopes, ref),
         {:ok, first, position} <- position(cursor, scope) do
      remaining = size - length(first)

      ids =
        if remaining == 0 do
          []
        else
          Repo.all(
            from(c in Comment,
              where:
                c.article_id == ^scope.article_id and c.thread == ^scope.thread and
                  c.id > ^position,
              order_by: c.id,
              limit: ^remaining,
              select: c.id
            )
          )
        end

      {:ok, first ++ Enum.map(ids, &{:comment, scope.thread, Integer.to_string(&1), ref})}
    end
  end

  def scan_keys(_, _), do: {:error, :invalid_page}

  defp position(nil, scope), do: {:ok, [article_key(scope)], 0}

  defp position(key, scope) do
    case parse_key(key, scope) do
      {:ok, :article} -> {:ok, [], 0}
      {:ok, id} -> {:ok, [], id}
      error -> error
    end
  end

  defp article_key(scope), do: {:article, scope.thread, scope.article_id, scope.scope_ref}

  @doc "按输入顺序返回完整文档，缺证、错绑及选版错误使整批失败。"
  def documents(keys, %Search.Ctx{} = ctx) when is_list(keys) and length(keys) in 1..@max_size do
    with {:ok, refs} <- refs(keys),
         {:ok, scopes} <- scopes(refs, ctx),
         {:ok, requests} <- requests(keys, scopes),
         {:ok, articles} <- articles(scopes),
         {:ok, comments} <- comments(requests) do
      assemble(requests, articles, comments)
    end
  end

  def documents(_, _), do: {:error, :invalid_batch}

  defp refs(keys) do
    cond do
      Enum.any?(keys, &(not is_tuple(&1) or tuple_size(&1) != 4)) -> {:error, :invalid_key}
      length(Enum.uniq(keys)) != length(keys) -> {:error, :duplicate_key}
      true -> {:ok, Enum.uniq(Enum.map(keys, &elem(&1, 3)))}
    end
  end

  defp requests(keys, scopes) do
    Enum.reduce_while(keys, {:ok, []}, fn key, {:ok, acc} ->
      scope = Map.fetch!(scopes, elem(key, 3))

      case parse_key(key, scope) do
        {:ok, id} -> {:cont, {:ok, [{key, scope, id} | acc]}}
        error -> {:halt, error}
      end
    end)
  end

  defp parse_key({:article, thread, id, ref}, %{thread: thread, article_id: id, scope_ref: ref}) do
    {:ok, :article}
  end

  defp parse_key({:comment, thread, value, ref}, %{thread: thread, scope_ref: ref})
       when is_binary(value) and byte_size(value) <= 19 do
    case Integer.parse(value) do
      {id, ""} when id in 1..@max_id ->
        if Integer.to_string(id) == value, do: {:ok, id}, else: {:error, :invalid_key}

      _ ->
        {:error, :invalid_key}
    end
  end

  defp parse_key(_, _), do: {:error, :invalid_key}

  defp scopes(refs, %Search.Ctx{purpose: :index, actor: nil, index_scopes: provided} = ctx)
       when is_map(provided) and is_list(ctx.communities) do
    requested = Map.take(provided, refs)

    if map_size(requested) == length(refs) and Enum.all?(requested, &valid_scope?(&1, ctx)) do
      bindings = Enum.map(requested, fn {_, scope} -> scope.physical_binding_id end)
      by_id = load_bindings(bindings)

      checked =
        Map.new(requested, fn {ref, scope} ->
          actual = Map.get(by_id, scope.physical_binding_id)
          {ref, validate_binding(actual, scope, ref)}
        end)

      if length(Enum.uniq(bindings)) == length(bindings) and
           Enum.all?(checked, fn {_, scope} -> scope end) do
        {:ok, checked}
      else
        {:error, :binding_mismatch}
      end
    else
      {:error, :invalid_scope}
    end
  end

  defp scopes(_, _), do: {:error, :invalid_scope}

  defp valid_scope?(
         {ref,
          %{
            physical_binding_id: id,
            community_ref: community,
            thread: thread,
            article_id: article
          }},
         ctx
       ) do
    ref in 1..@max_id and id in 1..@max_id and thread in @threads and is_binary(community) and
      community in ctx.communities and is_binary(article)
  end

  defp valid_scope?(_, _), do: false

  defp load_bindings(ids) do
    Repo.all(
      from(b in ArticleBinding,
        join: a in Article,
        on: a.id == b.article_id and a.thread == b.thread,
        join: c in Community,
        on: c.id == b.community_id,
        join: l in ArticleLifecycle,
        on: l.article_id == a.id,
        left_join: p in ArticlePublic,
        on: p.article_id == a.id,
        left_join: body in ArticlePublicBody,
        on: a.thread == :doc and body.article_id == a.id and body.snapshot_id == p.snapshot_id,
        left_join: snapshot in ArticleSnapshot,
        on: a.thread == :doc and snapshot.id == p.snapshot_id and snapshot.article_id == a.id,
        left_join: doc in ArticleSnapshotDoc,
        on: doc.snapshot_id == snapshot.id,
        left_join: dashboard in assoc(c, :dashboard),
        where: b.id in ^ids,
        select:
          {b.id,
           %{
             article_id: a.id,
             community_ref: c.ref,
             thread: a.thread,
             state: l.state,
             snapshot_id: p.snapshot_id,
             public_body_ready: not is_nil(body.snapshot_id) and not is_nil(body.plain_text),
             doc_snapshot_ready: not is_nil(doc.snapshot_id),
             enable: dashboard.enable
           }}
      )
    )
    |> Map.new()
  end

  defp validate_binding(
         %{article_id: id, community_ref: community, thread: thread} = actual,
         %{article_id: id, community_ref: community, thread: thread} = scope,
         ref
       ) do
    Map.merge(actual, %{physical_binding_id: scope.physical_binding_id, scope_ref: ref})
  end

  defp validate_binding(_, _, _), do: nil

  defp articles(scopes) do
    rows =
      scopes
      |> Map.values()
      |> Enum.group_by(& &1.thread)
      |> Enum.flat_map(fn {thread, group} ->
        article_sources(thread, Enum.map(group, & &1.physical_binding_id))
      end)

    by_id = Map.new(rows)

    projected =
      Map.new(scopes, fn {ref, scope} ->
        {ref, parent(scope, Map.get(by_id, scope.physical_binding_id))}
      end)

    {:ok, projected}
  end

  defp article_sources(thread, ids) do
    context = if thread == :doc, do: DocContext.public(), else: ArticleContext.public(thread)
    query = CMS.Gate.scope(Article, nil, :read, context)
    extension = extension(thread)

    Repo.all(
      from([a, gate_article_binding: b, gate_article_public: p, gate_community: c] in query,
        left_join: snapshot in ArticleSnapshot,
        on: snapshot.id == p.snapshot_id and snapshot.article_id == a.id,
        left_join: body in ArticlePublicBody,
        on: body.article_id == a.id and body.snapshot_id == p.snapshot_id,
        left_join: ext in ^extension,
        on: ext.snapshot_id == snapshot.id,
        where: b.id in ^ids,
        select:
          {b.id,
           %Article{
             id: a.id,
             thread: a.thread,
             title: p.title,
             snapshot_id: ext.snapshot_id,
             community: %{id: c.id, slug: c.slug},
             body: %{plain_text: body.plain_text}
           }}
      )
    )
  end

  defp extension(:post), do: ArticleSnapshotPost
  defp extension(:blog), do: ArticleSnapshotBlog
  defp extension(:doc), do: ArticleSnapshotDoc
  defp extension(:changelog), do: ArticleSnapshotChangelog

  defp comments(requests) do
    ids = for {_, _, id} <- requests, is_integer(id), uniq: true, do: id

    bindings =
      for {_, scope, id} <- requests, is_integer(id), uniq: true, do: scope.physical_binding_id

    if ids == [] do
      {:ok, {%{}, %{}}}
    else
      states =
        Repo.all(
          from(c in Comment,
            join: l in CommentLifecycle,
            on: l.comment_id == c.id,
            where: c.id in ^ids,
            select: {c.id, {c.article_id, c.thread, l.state}}
          )
        )

      query = CMS.Gate.scope(Comment, nil, :read, CommentContext.all_public())

      bodies =
        Repo.all(
          from([c, gate_comment_binding: b, gate_comment_lifecycle: l] in query,
            left_join: body in CommentBody,
            on: body.comment_id == c.id,
            where: c.id in ^ids and b.id in ^bindings and l.state == :visible,
            select:
              {{b.id, c.id},
               %Comment{
                 id: c.id,
                 article_id: c.article_id,
                 body: %CommentBody{
                   version: body.version,
                   body_hash: body.body_hash,
                   plain_text: body.plain_text,
                   project_selection: :search
                 }
               }}
          )
        )

      {:ok, {Map.new(states), Map.new(bodies)}}
    end
  end

  defp assemble(requests, articles, comments) do
    Enum.reduce_while(requests, {:ok, []}, fn {key, scope, id}, {:ok, acc} ->
      with {:ok, parent} <- Map.fetch!(articles, scope.scope_ref),
           {:ok, content} <- content(scope, parent, comments, id) do
        {type, thread, resource, ref} = key

        base = %{
          type: type,
          thread: thread,
          resource_ref: resource,
          scope_ref: ref,
          article_id: scope.article_id,
          community_ref: scope.community_ref
        }

        {:cont, {:ok, [Map.merge(base, content) | acc]}}
      else
        {:error, reason} -> {:halt, {:error, {key, reason}}}
      end
    end)
  end

  defp parent(%{state: :destroy}, _), do: {:ok, %{state: :deleted}}

  defp parent(%{state: state}, _) when state in [:draft, :deleted] do
    {:ok, %{state: :withdrawn}}
  end

  defp parent(%{snapshot_id: nil}, _), do: {:error, :missing_publication}

  # Doc 的 Gate 同时检查公开树和正文。先独立核实选版，避免把损坏的投影当成撤回。
  defp parent(%{thread: :doc, public_body_ready: false}, _), do: {:error, :missing_public_body}
  defp parent(%{thread: :doc, doc_snapshot_ready: false}, _), do: {:error, :snapshot_mismatch}
  defp parent(_, nil), do: {:ok, %{state: :withdrawn}}

  defp parent(scope, source) do
    with {:ok, fields} <- CMS.FrontDesk.project(source, @article_fields),
         true <-
           fields.snapshot_id == scope.snapshot_id and fields.identity.id == scope.article_id and
             fields.identity.thread == scope.thread do
      case Enable.thread?(%{dashboard: %{enable: scope.enable}}, scope.thread) do
        {:ok, _} ->
          {:ok, Map.put(Map.take(fields, [:snapshot_id, :plain_text, :title]), :state, :active)}

        {:error, _} ->
          {:ok, %{state: :withdrawn}}
      end
    else
      false -> {:error, :snapshot_mismatch}
      error -> error
    end
  end

  defp content(_, parent, _, :article), do: {:ok, parent}

  defp content(scope, parent, {states, bodies}, id) do
    case Map.get(states, id) do
      {article, thread, state} when article == scope.article_id and thread == scope.thread ->
        comment_content(
          parent,
          state,
          Map.get(bodies, {scope.physical_binding_id, id}),
          id,
          article
        )

      _ ->
        {:error, :comment_mismatch}
    end
  end

  defp comment_content(%{state: :deleted}, _, _, _, _), do: {:ok, %{state: :deleted}}

  defp comment_content(_, state, _, _, _) when state in [:deleted, :destroy] do
    {:ok, %{state: :deleted}}
  end

  defp comment_content(%{state: :withdrawn}, _, _, _, _), do: {:ok, %{state: :withdrawn}}
  defp comment_content(_, _, nil, _, _), do: {:ok, %{state: :withdrawn}}

  defp comment_content(_, :visible, source, id, article) do
    with {:ok, fields} <- CMS.FrontDesk.project(source, @comment_fields),
         true <- fields.identity == %{id: id, article_id: article} do
      {:ok,
       %{
         state: :active,
         plain_text: fields.plain_text,
         body_hash: fields.body_hash,
         body_version: fields.version
       }}
    else
      false -> {:error, :comment_mismatch}
      error -> error
    end
  end
end
