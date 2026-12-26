defmodule GroupherServer.CMS.Press do
  @moduledoc """
  Public CMS facade for side-effect-free Press output projections and config.

  Press reads never increment Article views or expose Drafts/history. The
  facade preserves the external API while owner modules handle queries,
  projections, config transactions, and post-commit invalidation.

  Business position:

      GraphQL resolver / job
        -> CMS.Press facade
        -> Query / Commands / Effects
  """

  alias GroupherServer.{Accounts, CMS}

  alias Accounts.Model.User
  alias CMS.Model.{Community, PressConfig}
  alias CMS.Press.{Commands, Effects, Invalidation, Query}

  @doc "Reads persisted or legacy Press configuration."
  @spec config(Community.t() | String.t()) :: {:ok, PressConfig.t() | map()} | {:error, term()}
  def config(community), do: Query.config(community)

  @doc "Updates Press config through a `receipt_pipeline`."
  @spec update_config(Community.t() | String.t(), map(), User.t(), Ecto.UUID.t()) ::
          {:ok, PressConfig.t()} | {:error, term()}
  def update_config(community, attrs, %User{} = actor, command_id) do
    Commands.UpdateConfig.execute(community, attrs, actor, command_id)
  end

  @doc "在消费事务中登记原社区失效意图。"
  defdelegate handoff_invalidation(community, ref), to: Effects, as: :handoff

  @doc "确认前核对失效意图和对应唤醒。"
  defdelegate verify_invalidation(community, ref), to: Effects, as: :verify_handoff

  @doc "Delivers Press cache invalidation for an already-committed effect."
  @spec invalidate(Community.t() | String.t() | integer()) ::
          {:ok, :pass} | {:error, term()}
  def invalidate(community), do: Invalidation.invalidate(community)

  @doc "Reads one current public Article projection."
  @spec article(map()) :: {:ok, map()} | {:error, term()}
  def article(path), do: Query.article(path)

  @doc "Reads one Community RSS feed."
  @spec community_rss_feed(Community.t() | String.t(), map() | keyword()) ::
          {:ok, map()} | {:error, term()}
  def community_rss_feed(community, opts \\ %{}), do: Query.community_rss_feed(community, opts)

  @doc "Reads one thread RSS feed."
  @spec thread_rss_feed(Community.t() | String.t(), atom(), map() | keyword()) ::
          {:ok, map()} | {:error, term()}
  def thread_rss_feed(community, thread, opts \\ %{}) do
    Query.thread_rss_feed(community, thread, opts)
  end

  @doc "Reads the current Press site manifest."
  @spec site_manifest(Community.t() | String.t()) :: {:ok, map()} | {:error, term()}
  def site_manifest(community), do: Query.site_manifest(community)

  @doc false
  def site_manifest(community, opts) when is_list(opts), do: Query.site_manifest(community, opts)
end
