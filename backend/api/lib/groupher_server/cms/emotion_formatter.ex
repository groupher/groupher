defmodule GroupherServer.CMS.EmotionFormatter do
  @moduledoc """
  Transforms internal emotion embeds into sparse API-facing arrays.

  Example:

      iex> EmotionFormatter.format(
      ...>   %{
      ...>     beer_count: 2,
      ...>     latest_beer_users: [%{login: "alice"}, %{login: "bob"}],
      ...>     viewer_has_beered: true,
      ...>     heart_count: 0
      ...>   },
      ...>   :article
      ...> )
      [
        %{
          type: :beer,
          count: 2,
          viewer_has_reacted: true,
          latest_users: [%{login: "alice"}, %{login: "bob"}],
          preview_revision: 0,
          preview_pending: false
        }
      ]

  Public zero-count emotions are omitted; a current private reaction is visible before publication.

  Business position:

      GraphQL resolver / job
        -> CMS facade
        -> EmotionFormatter
        -> Repo / external boundary
  """

  alias GroupherServer.CMS
  @article_emotions CMS.Artiment.Config.emotions()
  @comment_emotions CMS.Artiment.Config.comment_emotions()
  @all_emotions (@article_emotions ++ @comment_emotions) |> Enum.uniq()

  @doc """
  Transforms internal emotion embeds into a sparse API-facing array.

  Public zero-count emotions are omitted and the result is sorted by count
  descending, then by emotion name.

  ## Examples

      EmotionFormatter.format(%{beer_count: 2, latest_beer_users: users, viewer_has_beered: true}, :article)
      #=> [%{
      #=>   type: :beer, count: 2, viewer_has_reacted: true, latest_users: users,
      #=>   preview_revision: 0, preview_pending: false
      #=> }]

  """
  @spec format(map() | nil, :article | :comment | nil) :: [map()]
  def format(%{emotions: emotions}, article_type), do: format(emotions, article_type)
  def format(nil, _kind), do: []
  def format(%_{} = emotions, article_type), do: format(Map.from_struct(emotions), article_type)

  def format(emotions, article_type) when is_map(emotions) do
    supported_emotions(article_type)
    |> Enum.reduce([], fn emotion, acc ->
      count = Map.get(emotions, :"#{emotion}_count", 0) || 0

      viewer_has_reacted = Map.get(emotions, :"viewer_has_#{emotion}ed", false) || false

      if count > 0 or viewer_has_reacted do
        latest_users = Map.get(emotions, :"latest_#{emotion}_users", [])

        stat = %{
          type: emotion,
          count: count,
          viewer_has_reacted: viewer_has_reacted,
          latest_users: latest_users,
          preview_revision: Map.get(emotions, :"#{emotion}_preview_revision", 0),
          preview_pending: Map.get(emotions, :"#{emotion}_preview_pending", false)
        }

        key = :"published_viewer_has_#{emotion}ed"

        stat =
          if Map.has_key?(emotions, key),
            do: Map.put(stat, :published_viewer_has_reacted, Map.get(emotions, key)),
            else: stat

        [stat | acc]
      else
        acc
      end
    end)
    |> Enum.sort_by(fn %{count: count, type: type} -> {-count, Atom.to_string(type)} end)
  end

  @doc "Returns public reaction totals without viewer flags or latest-user snapshots."
  @spec counts(map() | nil, :article | :comment | nil) :: [map()]
  def counts(%{emotions: emotions}, article_type), do: counts(emotions, article_type)
  def counts(nil, _article_type), do: []
  def counts(%_{} = emotions, article_type), do: counts(Map.from_struct(emotions), article_type)

  def counts(emotions, article_type) when is_map(emotions) do
    supported_emotions(article_type)
    |> Enum.reduce([], fn emotion, acc ->
      count = Map.get(emotions, :"#{emotion}_count", 0) || 0

      if count > 0, do: [%{type: emotion, count: count} | acc], else: acc
    end)
    |> Enum.sort_by(fn %{count: count, type: type} -> {-count, Atom.to_string(type)} end)
  end

  defp supported_emotions(:article), do: @article_emotions
  defp supported_emotions(:comment), do: @comment_emotions
  defp supported_emotions(_), do: @all_emotions
end
