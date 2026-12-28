defmodule GroupherServer.Search.OwnedArtiments do
  @moduledoc """
  已接管索引的可信文章与评论全文入口。调用方提供服务端授权上下文。

      公开入口上下文 -> 已接管索引版本 -> CMS 确认及实时统计
  """

  @behaviour GroupherServer.Search.Provider

  alias GroupherServer.Search
  alias Search.{ArticleIndex, CommentIndex, Ctx, Execution, IndexOwnership}
  alias Search.{PgArticles, PgComments, Query, Registry}

  @doc "执行文章或评论全文分页，整个调用只交付同一接管版本的结果。"
  def run(input, ctx, pagi) do
    read(input, ctx, fn query, trusted -> Execution.run(query, trusted, pagi) end)
  end

  @doc "执行全文建议，沿用接管校验和 CMS 当前授权。"
  def suggest_public(input, ctx) do
    read(input, ctx, &Execution.suggest/2)
  end

  @impl true
  def search_resources do
    [spec] = ArticleIndex.search_resources()
    [%{spec | engine: __MODULE__}]
  end

  @impl true
  defdelegate search_capabilities(ctx), to: GroupherServer.CMS

  @impl true
  def search(query, ctx, candidates) do
    case resource_type(query) do
      [:article] -> ArticleIndex.search(query, ctx, candidates)
      [:comment] -> CommentIndex.search(query, ctx, candidates)
      _ -> {:error, :capability_unavailable}
    end
  end

  @impl true
  defdelegate suggest(query, ctx), to: ArticleIndex

  @impl true
  defdelegate scan_keys(page, ctx), to: ArticleIndex

  @impl true
  defdelegate documents(keys, ctx), to: ArticleIndex

  @doc false
  def version do
    case IndexOwnership.owned_index_version() do
      {:ok, version} -> version
      {:error, _} -> nil
    end
  end

  @doc false
  def fetch(query, ctx, position, size) do
    case resource_type(query) do
      [:article] -> PgArticles.fetch(query, ctx, position, size)
      [:comment] -> PgComments.fetch(query, ctx, position, size)
      _ -> {:error, :capability_unavailable}
    end
  end

  defp resource_type(query) do
    query.scopes
    |> Enum.map(& &1.selectors.type)
    |> Enum.uniq()
  end

  defp read(input, %Ctx{entry: :global, purpose: :global_search} = ctx, execute) do
    ctx = Ctx.start(ctx)

    with {:ok, %Query{text: text} = query} when text != "" <- Query.decode(input),
         {:ok, _} <- Execution.ready(ctx),
         version when is_binary(version) <- version(),
         {:ok, registry} <- Registry.build([__MODULE__]),
         {:ok, result} <- execute.(query, %{ctx | registry: registry}),
         ^version <- version(),
         {:ok, _} <- Execution.ready(ctx) do
      {:ok, result}
    else
      {:ok, %Query{text: ""}} -> {:error, :invalid_query}
      {:error, _} = error -> error
      _ -> {:error, :source_unavailable}
    end
  end

  defp read(_, _, _), do: {:error, :capability_unavailable}
end
