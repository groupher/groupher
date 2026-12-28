defmodule GroupherServerWeb.Resolvers.CMS.Search do
  @moduledoc """
  Adapts CMS search fields to public Community and Artiment search facades.

      GraphQL search field -> this resolver -> CMS search facade
  """

  alias GroupherServer.{CMS, Search}

  @doc "Searches communities by title, using the category and viewer when supplied."
  def search_communities(_root, %{title: title, category: category}, %{context: %{cur_user: user}}) do
    CMS.search_communities(title, category, user)
  end

  def search_communities(_root, %{title: title, category: category}, _info) do
    CMS.search_communities(title, category)
  end

  def search_communities(_root, %{title: title}, %{context: %{cur_user: user}}) do
    CMS.search_communities(title, user)
  end

  def search_communities(_root, %{title: title}, _info) do
    CMS.search_communities(title)
  end

  @doc "Searches CMS content with the supplied search query and pagination input."
  def search_artiments(_root, %{query: query} = args, _info) do
    CMS.search_artiments(query, Map.get(args, :pagi))
  end

  @doc "查询指定社区中已接管的公开文章索引。"
  def search_owned_articles(_root, args, %{context: context}) do
    search_owned(:article, args, context)
  end

  @doc "查询指定社区中已接管的评论索引，保留当前读取者权限。"
  def search_owned_comments(_root, args, %{context: context}) do
    search_owned(:comment, args, context)
  end

  defp search_owned(type, args, context) do
    %{text: text, community_ref: community, thread: thread} = args
    viewer = Map.get(context, :cur_user)
    actor = if viewer, do: viewer.id

    ctx = %Search.Ctx{
      registry: %{},
      entry: :global,
      purpose: :global_search,
      actor: actor,
      communities: [community]
    }

    query = %{
      "version" => 1,
      "text" => text,
      "sources" => [
        %{
          "resource" => "artiment",
          "filter" => %{
            "and" => [
              %{"field" => "type", "op" => "eq", "value" => Atom.to_string(type)},
              %{"field" => "thread", "op" => "eq", "value" => Atom.to_string(thread)}
            ]
          }
        }
      ]
    }

    paging = Map.get(args, :pagi) || %{cursor: %{first: 20}}
    label = type |> Atom.to_string() |> String.capitalize()

    case Search.run_owned_artiments(query, ctx, paging) do
      {:error, :source_unavailable} ->
        {:error,
         %{message: "#{label} search is unavailable", extensions: %{code: "SEARCH_UNAVAILABLE"}}}

      {:error, :cursor_query_mismatch} ->
        {:error,
         %{message: "Search cursor has expired", extensions: %{code: "SEARCH_CURSOR_EXPIRED"}}}

      {:error, _} ->
        {:error,
         %{message: "#{label} search could not complete", extensions: %{code: "SEARCH_REJECTED"}}}

      result ->
        result
    end
  end
end
