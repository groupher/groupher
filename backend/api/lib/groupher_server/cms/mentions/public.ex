defmodule GroupherServer.CMS.Mentions.Public do
  @moduledoc """
  将当前社区的公开编号转换为授权焦点，只向调用方返回获准的定位。

      公开路径 -> FrontDesk -> 单跳查询 -> 公开节点与边
  """

  alias GroupherServer.{Accounts, CMS, Repo}
  alias CMS.FrontDesk
  alias CMS.Model.ArticleBinding
  alias CMS.Mentions.Query

  @threads [:post, :blog, :changelog, :doc, :ticket]

  @doc "读取单跳、正向、反向或评论选择器的一页。"
  def page(community, direction, locator, after_cursor, first) do
    opts = [after: after_cursor, first: first]

    with {:ok, focus} <- focus(community, direction, locator),
         {:ok, result} <- read(community, direction, focus, opts) do
      {:ok, render(direction, result)}
    else
      {:error, :invalid_mention_cursor} -> {:error, CMS.ErrorCat.mentions_graph_invalid_cursor()}
      {:error, :invalid_mention_page} -> {:error, CMS.ErrorCat.mentions_graph_invalid_request()}
      {:error, _} -> {:error, CMS.ErrorCat.mentions_graph_not_found()}
    end
  end

  defp focus(community, :incoming, %{type: :user, user_login: login}) when is_binary(login) do
    with {:ok, _} <- FrontDesk.community(community),
         %Accounts.Model.User{id: id} <- Repo.get_by(Accounts.Model.User, login: login) do
      {:ok, {:user, id}}
    else
      _ -> {:error, :mention_focus_unavailable}
    end
  end

  defp focus(community, :incoming, %{type: type, locator: %{type: type} = locator}) do
    focus(community, :target, locator)
  end

  defp focus(community, direction, %{type: type, article_inner_id: inner} = locator)
       when direction in [:graph, :target, :outgoing, :comments] and type in @threads do
    with nil <- Map.get(locator, :comment_inner_id),
         {:ok, id} <- number(inner),
         {:ok, article} <-
           FrontDesk.article(%{community: community, thread: type, inner_id: id}, view: :identity) do
      {:ok, {:article, article.id}}
    else
      _ -> {:error, :invalid_mention_focus}
    end
  end

  defp focus(community, direction, %{
         type: :comment,
         article_inner_id: parent,
         comment_inner_id: inner
       })
       when direction in [:graph, :target, :outgoing] do
    with {:ok, site} <- FrontDesk.community(community),
         {:ok, parent_id} <- number(parent),
         {:ok, comment_id} <- number(inner),
         %ArticleBinding{thread: thread} <-
           Repo.get_by(ArticleBinding, community_id: site.id, inner_id: parent_id),
         path = %{community: community, thread: thread, inner_id: parent_id},
         {:ok, %{comment_id: id}} <-
           FrontDesk.comment(%{article: path, inner_id: comment_id}, view: :identity) do
      {:ok, {:comment, id}}
    else
      _ -> {:error, :mention_focus_unavailable}
    end
  end

  defp focus(_, _, _), do: {:error, :invalid_mention_focus}

  defp number(id) when is_integer(id) and id > 0, do: {:ok, id}

  defp number(id) when is_binary(id) do
    case Integer.parse(id) do
      {n, ""} when n > 0 -> {:ok, n}
      _ -> {:error, :invalid_mention_focus}
    end
  end

  defp number(_), do: {:error, :invalid_mention_focus}

  defp read(community, :comments, focus, opts), do: Query.comments(community, focus, opts)
  defp read(community, direction, focus, opts), do: Query.page(community, direction, focus, opts)

  defp render(:comments, page) do
    Map.put(pagination(page), :comments, Enum.map(page.entries, &locator/1))
  end

  defp render(:graph, page) do
    nodes = [page.focus | Enum.flat_map(page.entries, &[&1.source, &1.target])]
    nodes = nodes |> Enum.uniq_by(& &1.url) |> Enum.map(&public_node/1)

    edges =
      for row <- page.entries do
        %{
          id: row.id,
          from: row.source.url,
          to: row.target.url,
          occurrences_count: row.occurrences_count
        }
      end

    Map.merge(pagination(page), %{nodes: nodes, edges: edges})
  end

  defp render(_, page) do
    entries =
      for row <- page.entries do
        %{
          id: row.id,
          source: public_node(row.source),
          target_type: row.target.type,
          target: target(row.target),
          mention_case: row.reference_type,
          occurrences_count: row.occurrences_count,
          mentioned_at: row.first_seen_at
        }
      end

    Map.put(pagination(page), :entries, entries)
  end

  defp pagination(page) do
    %{has_next_page: not is_nil(page.next_cursor), end_cursor: page.next_cursor}
  end

  defp target(%{type: :user} = user) do
    Map.merge(user, %{status: :readable, __typename: :mention_user_target})
  end

  defp target(%{type: :url} = url), do: Map.put(url, :__typename, :mention_url_target)
  defp target(content), do: public_node(content)

  defp public_node(content) do
    %{
      id: content.url,
      type: content.type,
      title: Map.get(content, :title),
      status: :readable,
      can_open: true,
      url: content.url,
      locator: locator(content)
    }
  end

  defp locator(%{type: :comment} = comment) do
    %{
      type: :comment,
      article_inner_id: comment.article_inner_id,
      comment_inner_id: comment.inner_id
    }
  end

  defp locator(article), do: %{type: article.type, article_inner_id: article.inner_id}
end
