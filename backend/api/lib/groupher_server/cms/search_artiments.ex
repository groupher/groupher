defmodule GroupherServer.CMS.SearchArtiments do
  @moduledoc """
  Public facade for platform-neutral Artiment search and indexing.

  Business position:

      GraphQL resolver / job
        -> CMS facade
        -> SearchArtiments
        -> Repo / external boundary
  """

  alias __MODULE__.{Artiment, Config, Query}
  alias Helper.T

  @doc "Searches with a validated SearchArtiments query using the configured platform adapter."
  @spec search(map(), term()) :: T.domain_res(Helper.ORM.Pagi.Page.t())
  def search(%Query{} = query) do
    GroupherServer.Search.legacy_read(fn -> platform().search(query) end)
  end

  @doc "Builds a validated search query from raw attributes and canonical pagination input, then executes it."
  def search(attrs, pagi) when is_map(attrs) do
    with {:ok, query} <- Query.new(attrs, pagi) do
      search(query)
    end
  end

  @doc "Upserts canonical Article or Comment search projections through the configured adapter."
  @spec upsert([Artiment.t()], keyword()) :: T.done()
  def upsert(artiments, opts \\ []) when is_list(artiments) do
    deliver(:upsert, artiments, fn adapter -> adapter.upsert(artiments, opts) end)
  end

  @doc "Deletes search objects by their stable platform references."
  @spec delete([String.t()]) :: T.done()
  def delete(refs) when is_list(refs) do
    deliver(:delete, refs, fn adapter -> adapter.delete(refs) end)
  end

  @doc "Partially updates ranking metrics for existing search objects without creating them."
  @spec update_metrics([{String.t(), map()}]) :: T.done()
  def update_metrics(updates) when is_list(updates) do
    deliver(:metrics, updates, fn adapter -> adapter.update_metrics(updates) end)
  end

  defp deliver(action, request, send_request) do
    case platform() do
      __MODULE__.Algolia ->
        send_request.(__MODULE__.Algolia)

      adapter ->
        identity = ["synchronous", Atom.to_string(adapter)]

        with {:ok, attempt} <-
               GroupherServer.Search.begin_legacy_delivery(identity, action, request),
             {:ok, _} = result <- send_request.(adapter),
             {:ok, _} <- GroupherServer.Search.legacy_sync_completed(identity, attempt) do
          result
        end
    end
  end

  @doc "执行外部指标刷新并等待支持异步任务的提供方确认。"
  def update_metrics_confirmed(updates) do
    case platform() do
      __MODULE__.Algolia -> __MODULE__.Algolia.update_metrics(updates, wait_for_task: true)
      _adapter -> update_metrics(updates)
    end
  end

  @doc "执行外部删除并等待支持异步任务的提供方确认。"
  def delete_confirmed(refs) do
    case platform() do
      __MODULE__.Algolia -> __MODULE__.Algolia.delete(refs, wait_for_task: true)
      _adapter -> delete(refs)
    end
  end

  @doc "Runs `platform` through the public `SearchArtiments` boundary."
  @spec platform() :: module()
  def platform, do: Config.platform()

  @doc "Runs `queue` through the public `SearchArtiments` boundary."
  @spec queue() :: module()
  def queue, do: Config.queue()
end
