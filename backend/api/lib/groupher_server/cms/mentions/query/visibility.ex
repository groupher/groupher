defmodule GroupherServer.CMS.Mentions.Query.Visibility do
  @moduledoc """
  只从请求社区的当前绑定解析公开路径。内部身份用于匹配，返回值仅保留获准字段。

      请求社区 -> FrontDesk -> 获准关系
  """

  import Ecto.Query

  alias GroupherServer.{Accounts, CMS, Repo}
  alias Accounts.Model.User
  alias CMS.Articles.BindingInstances
  alias CMS.FrontDesk
  alias CMS.Model.{ArticleBinding, ArticlePublic, Comment, CommentBody}

  @front_desk_batch 100

  def entries(community, rows) do
    refs = Enum.flat_map(rows, fn row -> [source(row), target(row)] end)

    with {:ok, nodes} <- resolve(community, refs),
         {:ok, revisions} <- revisions(rows) do
      entries =
        for row <- rows,
            from = Map.get(nodes, source(row)),
            to = Map.get(nodes, target(row)),
            from && to,
            selected?(row, revisions),
            matches_scope?(from, row.source_binding_ref),
            matches_scope?(to, row.target_binding_ref),
            source(row) != target(row) do
          %{
            id: row.id,
            source: from.public,
            target: to.public,
            reference_type: row.reference_type,
            occurrences_count: row.occurrences_count,
            first_seen_at: row.first_seen_at
          }
        end

      {:ok, entries}
    end
  end

  defp revisions(rows) do
    articles = for row <- rows, is_binary(row.source_article_id), do: row.source_article_id
    comments = for row <- rows, is_integer(row.source_comment_id), do: row.source_comment_id

    snapshots =
      if articles == [] do
        []
      else
        Repo.all(
          from(public in ArticlePublic,
            where: public.article_id in ^articles,
            select: {{:article, public.article_id}, public.snapshot_id}
          )
        )
      end

    bodies =
      if comments == [] do
        []
      else
        Repo.all(
          from(body in CommentBody,
            where: body.comment_id in ^comments,
            select: {{:comment, body.comment_id}, {body.version, body.body_hash}}
          )
        )
      end

    {:ok, Map.new(snapshots ++ bodies)}
  end

  defp selected?(%{source_comment_id: nil} = row, revisions) do
    Map.get(revisions, source(row)) == row.snapshot_id
  end

  defp selected?(row, revisions) do
    Map.get(revisions, source(row)) == {row.comment_version, row.comment_body_hash}
  end

  def resolve(community, refs) do
    refs = Enum.uniq(refs)
    comments = comments(refs)
    article_ids = for {:article, id} <- refs, do: id
    parent_ids = Enum.map(comments, & &1.article_id)
    bindings = bindings(community.id, Enum.uniq(article_ids ++ parent_ids))

    with {:ok, active} <- active_bindings(bindings),
         {:ok, articles} <- articles(community, bindings, active),
         {:ok, discussions} <- discussions(community, comments, bindings, articles) do
      nodes = Map.merge(articles, discussions)
      {:ok, Map.merge(nodes, users_and_links(refs))}
    end
  end

  defp source(%{source_article_id: nil, source_comment_id: id}), do: {:comment, id}
  defp source(%{source_article_id: id}), do: {:article, id}

  defp target(%{target_article_id: id}) when is_binary(id), do: {:article, id}
  defp target(%{target_comment_id: id}) when is_integer(id), do: {:comment, id}
  defp target(%{target_user_id: id}) when is_integer(id), do: {:user, id}
  defp target(%{normalized_url: url}), do: {:url, url}

  defp matches_scope?(_, nil), do: true
  defp matches_scope?(node, ref), do: node.scope_ref == ref

  defp comments(refs) do
    ids = for {:comment, id} <- refs, do: id

    if ids == [] do
      []
    else
      Repo.all(
        from(c in Comment, where: c.id in ^ids, select: struct(c, [:id, :article_id, :inner_id]))
      )
    end
  end

  defp bindings(_, []), do: []

  defp bindings(community_id, ids) do
    Repo.all(
      from(binding in ArticleBinding,
        where: binding.community_id == ^community_id and binding.article_id in ^ids,
        where: not is_nil(binding.inner_id)
      )
    )
  end

  defp active_bindings([]), do: {:ok, %{}}

  defp active_bindings(bindings) do
    with {:ok, instances} <- BindingInstances.resolve_active_scopes_in_transaction(bindings) do
      {:ok, Map.new(instances, &{&1.article_id, &1.id})}
    end
  end

  defp articles(_, [], _), do: {:ok, %{}}

  defp articles(community, bindings, active) do
    refs = Enum.map(bindings, &%{key: &1.article_id, type: &1.thread, article_id: &1.article_id})

    with {:ok, statuses} <- read_batches(refs, &FrontDesk.artiment_status(community, &1)) do
      statuses = Map.new(statuses)

      nodes =
        for binding <- bindings,
            %{status: :readable, article_inner_id: inner, url: url, title: title} <-
              [Map.get(statuses, binding.article_id)],
            inner == binding.inner_id and is_binary(url),
            into: %{} do
          public = %{type: binding.thread, inner_id: inner, title: title, url: url}

          {{:article, binding.article_id},
           %{scope_ref: Map.fetch!(active, binding.article_id), public: public}}
        end

      {:ok, nodes}
    end
  end

  defp discussions(_, [], _, _), do: {:ok, %{}}

  defp discussions(community, comments, bindings, articles) do
    by_article = Map.new(bindings, &{&1.article_id, &1})

    paths =
      for comment <- comments,
          Map.has_key?(articles, {:article, comment.article_id}),
          binding = Map.fetch!(by_article, comment.article_id),
          is_integer(comment.inner_id) do
        %{
          article: %{
            community: community.slug,
            thread: binding.thread,
            inner_id: binding.inner_id
          },
          inner_id: comment.inner_id
        }
      end

    with {:ok, visible} <- read_batches(paths, &FrontDesk.comment/1) do
      nodes =
        for %{comment: comment, article: parent} <- visible,
            source = Map.fetch!(articles, {:article, comment.article_id}),
            url = FrontDesk.comment_url(parent, comment.inner_id),
            is_binary(url),
            into: %{} do
          public = %{
            type: :comment,
            inner_id: comment.inner_id,
            article_inner_id: source.public.inner_id,
            url: url
          }

          {{:comment, comment.id}, %{scope_ref: source.scope_ref, public: public}}
        end

      {:ok, nodes}
    end
  end

  defp read_batches(refs, read) do
    refs
    |> Enum.chunk_every(@front_desk_batch)
    |> Enum.reduce_while({:ok, []}, fn batch, {:ok, results} ->
      case read.(batch) do
        {:ok, found} -> {:cont, {:ok, [found | results]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, results} -> {:ok, results |> Enum.reverse() |> Enum.concat()}
      {:error, _} = error -> error
    end
  end

  defp users_and_links(refs) do
    ids = for {:user, id} <- refs, do: id

    users =
      if ids == [] do
        []
      else
        Repo.all(from(user in User, where: user.id in ^ids, select: {user.id, user.login}))
      end

    nodes =
      for {id, login} <- users, is_binary(login), into: %{} do
        {{:user, id},
         %{scope_ref: nil, public: %{type: :user, login: login, url: "/u/#{URI.encode(login)}"}}}
      end

    for {:url, url} <- refs, safe_link?(url), into: nodes do
      {{:url, url}, %{scope_ref: nil, public: %{type: :url, url: url}}}
    end
  end

  defp safe_link?(url) do
    case URI.parse(url) do
      %URI{scheme: scheme, host: host} when scheme in ["http", "https"] and is_binary(host) ->
        true

      %URI{scheme: nil, host: nil, path: "/" <> path} ->
        not String.starts_with?(path, ["/", "\\"])

      _ ->
        false
    end
  end
end
