defmodule GroupherServer.Search.CommentIndex do
  @moduledoc """
  显式登记的评论全文候选，确认由 CMS 当前 Gate 和正文版本负责。

      搜索资源声明 -> 评论候选 -> CMS 当前授权确认
  """

  @behaviour GroupherServer.Search.Provider
  alias GroupherServer.{CMS, Search}

  @impl true
  def search_resources do
    spec = Enum.find(CMS.search_resources(), &(&1.resource == :artiment))
    [Map.merge(spec, %{structured_only: false, index: true, engine: Search.PgComments})]
  end

  @impl true
  def search_capabilities(ctx) do
    with {:ok, %{artiment: scopes}} <- CMS.search_capabilities(ctx) do
      {:ok, %{artiment: Enum.filter(scopes, &(&1.selectors.type == :comment))}}
    end
  end

  @impl true
  def search(query, ctx, candidates) when is_list(candidates) do
    CMS.confirm_search_comments(query, ctx, candidates)
  end

  def search(query, ctx, paging), do: CMS.search(query, ctx, paging)

  @impl true
  defdelegate suggest(query, ctx), to: CMS

  @impl true
  defdelegate scan_keys(page, ctx), to: CMS

  @impl true
  defdelegate documents(keys, ctx), to: CMS
end
