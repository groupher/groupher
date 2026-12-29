defmodule GroupherServer.CMS.Communities.Tags.Query do
  @moduledoc """
  Read-only query boundary for community tags and tag groups.

  Business position:

      GraphQL / query caller
        -> CMS.Communities.Tags.Query
        -> Repo
        -> tag-group projection
  """

  import Ecto.Query, warn: false
  import Helper.Utils, only: [done: 1]

  alias GroupherServer.{CMS, Repo}

  alias CMS.Artiment.Threads
  alias CMS.Model.{CommunityTag, CommunityTagGroup}
  alias Helper.T

  @threads Threads.enums()

  @doc "Returns tag-group titles keyed by id in one query."
  @spec group_titles([T.id()]) :: map()
  def group_titles(ids) when is_list(ids) do
    CommunityTagGroup
    |> where([group], group.id in ^Enum.uniq(ids))
    |> select([group], {group.id, group.title})
    |> Repo.all()
    |> Map.new()
  end

  @doc "Lists tag groups and their ordered tags through the read boundary."
  @spec groups(map()) :: {:ok, list(CommunityTagGroup.t())} | {:error, any()}
  def groups(filter) when is_map(filter) do
    if Enum.all?(Map.keys(filter), &(&1 in [:community, :community_id, :thread])) do
      list_groups(filter)
    else
      {:error, CMS.ErrorCat.invalid_body("Unsupported tag group filter")}
    end
  end

  defp list_groups(filter) do
    CommunityTagGroup
    |> filter_community_id(filter)
    |> filter_community_slug(filter)
    |> filter_thread(filter)
    |> order_by([g], asc: g.index, asc: g.id)
    |> preload([g],
      tags:
        ^from(t in CommunityTag,
          order_by: [asc: t.index, asc: t.id],
          preload: [:community, :tag_group]
        )
    )
    |> Repo.all()
    |> done()
  end

  defp filter_community_slug(query, %{community: slug}) do
    from(group in query,
      join: community in assoc(group, :community),
      where: community.slug == ^slug
    )
  end

  defp filter_community_slug(query, _), do: query

  defp filter_community_id(query, %{community_id: id}) do
    where(query, [group], group.community_id == ^id)
  end

  defp filter_community_id(query, _), do: query

  defp filter_thread(query, %{thread: thread}) when thread in @threads do
    where(query, [group], group.thread == ^thread)
  end

  defp filter_thread(query, %{thread: _}), do: where(query, false)
  defp filter_thread(query, _), do: query

  @doc "Loads a tag by its supported reference through the internal read boundary."
  def tag(id) do
    case Repo.get(CommunityTag, id) do
      %CommunityTag{} = tag -> {:ok, Repo.preload(tag, [:community, :tag_group])}
      nil -> {:ok, %CommunityTag{id: id}}
    end
  end

  @doc "Loads a tag group by its supported reference through the internal read boundary."
  def group(id) do
    case Repo.get(CommunityTagGroup, id) do
      %CommunityTagGroup{} = group ->
        {:ok, Repo.preload(group, tags: [:community, :tag_group])}

      nil ->
        {:ok, %CommunityTagGroup{id: id}}
    end
  end
end
