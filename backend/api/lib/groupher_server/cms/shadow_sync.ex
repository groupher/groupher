defmodule GroupherServer.CMS.ShadowSync do
  @moduledoc """
  Refreshes one page of user snapshots without changing participation membership.

      article/comment page + nested replies
        -> flatten display paths -> one Snapshot batch -> restore original tree

  Counts, member order, owner revisions and persisted JSON remain unchanged.
  """

  alias GroupherServer.CMS
  alias CMS.{Model.Embeds, Snapshot}

  @member_fields [
    :comments_participants,
    :reply_participants,
    [:article_stats, :comments_participants]
  ]

  @doc "Refreshes explicit user snapshot paths using the existing Snapshot boundary."
  @spec users_in([map()] | nil, [atom() | [atom()]], keyword()) :: [map()] | nil
  def users_in(items, fields, opts \\ []), do: Snapshot.users_in(items, fields, opts)

  @doc "Refreshes the user display fields on one Article."
  @spec refresh_article(map(), keyword()) :: map()
  def refresh_article(article, opts \\ []) do
    [article] |> refresh_articles(opts) |> List.first()
  end

  @doc "Refreshes Article participants in a single page-wide user batch."
  @spec refresh_articles([map()] | nil, keyword()) :: [map()] | nil
  def refresh_articles(articles, opts \\ []) do
    refresh_tree(articles, @member_fields, opts)
  end

  @doc "Refreshes Comment participants, including all reply previews."
  @spec refresh_comments([map()] | nil, keyword()) :: [map()] | nil
  def refresh_comments(comments, opts \\ []) do
    refresh_tree(comments, @member_fields, opts)
  end

  defp refresh_tree(nil, _fields, _opts), do: nil
  defp refresh_tree([], _fields, _opts), do: []

  defp refresh_tree(items, fields, opts) do
    nodes = flatten(items)

    refreshed =
      nodes
      |> Snapshot.users_in(fields, opts)
      |> Enum.map(&normalize_fields(&1, fields))

    {tree, []} = restore(items, refreshed)
    tree
  end

  defp flatten(items) do
    Enum.flat_map(items, fn item ->
      [item | flatten(reply_items(item))]
    end)
  end

  defp restore([], remaining), do: {[], remaining}

  defp restore([original | rest], [refreshed | remaining]) do
    {replies, remaining} = restore(reply_items(original), remaining)

    refreshed =
      if is_list(Map.get(original, :replies)) do
        Map.put(refreshed, :replies, replies)
      else
        refreshed
      end

    {rest, remaining} = restore(rest, remaining)
    {[refreshed | rest], remaining}
  end

  defp reply_items(item) do
    case Map.get(item, :replies) do
      replies when is_list(replies) -> replies
      _ -> []
    end
  end

  defp normalize_fields(item, fields) do
    Enum.reduce(fields, item, fn field, item ->
      path = Enum.map(List.wrap(field), &Access.key/1)

      case get_in(item, path) do
        users when is_list(users) -> put_in(item, path, Enum.map(users, &Embeds.User.normalize/1))
        _ -> item
      end
    end)
  end
end
