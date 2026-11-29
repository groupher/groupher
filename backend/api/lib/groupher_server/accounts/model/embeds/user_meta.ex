defmodule GroupherServer.Accounts.Model.Embeds.UserMeta.Macro do
  @moduledoc """
  Macro helpers for thread-specific fields in `UserMeta`.

  Thread lists are config-driven, so the embed generates published-count fields
  instead of hard-coding post/blog/changelog/doc field definitions.

  Business position:

      Accounts context
        -> Macro schema/changeset
        -> GroupherServer.Repo
        -> PostgreSQL
  """

  import Helper.Utils, only: [plural: 1]
  alias GroupherServer.CMS

  @threads CMS.list_configured_artiment_threads()

  @doc "Declares a zero-default `published_<plural_thread>_count` field for each configured thread."
  defmacro published_article_count_fields do
    @threads
    |> Enum.map(fn thread ->
      quote do
        field(unquote(:"published_#{plural(thread)}_count"), :integer, default: 0)
      end
    end)
  end
end

defmodule GroupherServer.Accounts.Model.Embeds.UserMeta do
  @moduledoc """
  Embedded account metadata for follows and per-thread publication totals.

  Business position:

      Accounts writes / CMS events
        -> UserMeta changeset
        -> User row
        -> Profile and permission read models
  """

  use Ecto.Schema
  use Accessible

  import Ecto.Changeset
  import GroupherServer.Accounts.Model.Embeds.UserMeta.Macro
  import Helper.Utils, only: [plural: 1]

  alias GroupherServer.CMS

  @threads CMS.list_configured_artiment_threads()

  @general_options %{
    is_maker: false,
    follower_user_ids: [],
    following_user_ids: [],
    subscribed_communities_ids: []
  }

  @optional_fields Map.keys(@general_options) ++
                     Enum.map(@threads, &:"published_#{plural(&1)}_count")

  @doc "Returns non-maker defaults, empty follow and subscription ID lists, and zero publication counts."
  def default_meta do
    published_article_counts =
      @threads
      |> Enum.reduce([], &(&2 ++ ["published_#{plural(&1)}_count": 0]))
      |> Enum.into(%{})

    @general_options |> Map.merge(published_article_counts)
  end

  embedded_schema do
    field(:is_maker, :boolean, default: false)

    field(:follower_user_ids, {:array, :integer}, default: [])
    field(:following_user_ids, {:array, :integer}, default: [])

    field(:subscribed_communities_ids, {:array, :id}, default: [])

    published_article_count_fields()
  end

  @doc "Casts maker status, follow and subscription ID lists, and per-thread publication counts."
  def changeset(struct, params) do
    struct |> cast(params, @optional_fields)
  end
end
