defmodule GroupherServer.Search.OwnedArticles do
  @moduledoc """
  已接管索引的可信文章全文入口。调用方提供服务端授权上下文。

      公开入口上下文 -> 已接管索引版本 -> CMS 确认及实时统计
  """

  @behaviour GroupherServer.Search.Provider

  alias GroupherServer.Search
  alias Search.{ArticleIndex, Ctx, Execution, IndexOwnership, PgArticles, Query, Registry}

  @doc "执行文章全文分页，整个调用只交付同一接管版本的结果。"
  def run(input, ctx, pagi) do
    read(input, ctx, fn query, trusted -> Execution.run(query, trusted, pagi) end)
  end

  @doc "执行文章全文建议，沿用接管校验和 CMS 当前授权。"
  def suggest_public(input, ctx) do
    read(input, ctx, &Execution.suggest/2)
  end

  @impl true
  def search_resources do
    [spec] = ArticleIndex.search_resources()
    [%{spec | engine: __MODULE__}]
  end

  @impl true
  defdelegate search_capabilities(ctx), to: ArticleIndex

  @impl true
  defdelegate search(query, ctx, candidates), to: ArticleIndex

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
  defdelegate fetch(query, ctx, position, size), to: PgArticles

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
