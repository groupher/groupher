defmodule GroupherServer.Search.ArticleIndex do
  @moduledoc """
  显式注册的文章索引候选。默认 CMS 注册表保留原结构化能力。

      CMS 能力 -> PG 候选 -> CMS 公开范围和实时统计
  """

  @behaviour GroupherServer.Search.Provider
  alias GroupherServer.{CMS, Search}

  @impl true
  def search_resources do
    spec = Enum.find(CMS.search_resources(), &(&1.resource == :artiment))
    [Map.merge(spec, %{structured_only: false, index: true, engine: Search.PgArticles})]
  end

  @impl true
  def search_capabilities(ctx) do
    with {:ok, %{artiment: scopes}} <- CMS.search_capabilities(ctx) do
      {:ok, %{artiment: Enum.filter(scopes, &(&1.selectors.type == :article))}}
    end
  end

  @impl true
  def search(query, ctx, candidates) when is_list(candidates) do
    CMS.confirm_search_articles(query, ctx, candidates)
  end

  def search(query, ctx, paging), do: CMS.search(query, ctx, paging)

  @impl true
  defdelegate suggest(query, ctx), to: CMS

  @impl true
  defdelegate scan_keys(page, ctx), to: CMS

  @impl true
  defdelegate documents(keys, ctx), to: CMS
end
