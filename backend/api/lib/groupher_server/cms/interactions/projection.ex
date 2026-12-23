defmodule GroupherServer.CMS.Interactions.Projection do
  @moduledoc """
  Routes reads and internal synchronization for derived Interaction state.

  `Projection` is rebuildable from reaction facts and durable view events. This
  facade contains no Ecto queries or projection mutation logic.

      CMS.Interactions -> Projection -> Query / Sync
  """

  alias __MODULE__.{Query, Sync}
  alias GroupherServer.{Accounts, CMS}
  alias CMS.Articles.Bindings
  alias CMS.Model.Article
  alias Accounts.Model.User

  @doc """
  Returns Interaction state for one Artiment and optional viewer.

  ## Examples

      Projection.viewer_state(article, viewer)

  """
  @spec viewer_state(struct(), User.t() | nil, keyword()) :: map() | {:error, term()}
  defdelegate viewer_state(artiment, viewer, opts \\ []), to: Query

  @doc """
  Returns Interaction states keyed by `{artiment_type, physical_id}`.

  ## Examples

      Projection.viewer_states([article, comment], viewer)

  """
  @spec viewer_states([struct()], User.t() | nil, keyword()) :: map() | {:error, term()}
  defdelegate viewer_states(artiments, viewer, opts \\ []), to: Query

  @doc "Reads the Article command viewer state without member previews."
  defdelegate article_command_state(article, viewer), to: Query

  @doc "Resolves public Article paths and returns ordered private Interaction state."
  defdelegate article_states_for_paths(paths, viewer, opts \\ []), to: Query

  @doc "Maps an already-read Article locator and private Interaction state without IO."
  @spec article_state(map(), map()) :: map()
  def article_state(article, interaction) do
    %{
      community: article.community,
      thread: article.thread,
      inner_id: article_inner_id(article),
      interaction_revision: interaction.interaction_revision || 0,
      viewer_has_upvoted: interaction.viewer_has_upvoted || false,
      published_upvotes_count: Map.get(interaction, :upvotes_count, 0),
      published_viewer_has_upvoted:
        Map.get(
          interaction,
          :published_viewer_has_upvoted,
          interaction.viewer_has_upvoted || false
        ),
      viewer_has_collected: interaction.viewer_has_collected || false,
      collect_revision: Map.get(interaction, :collect_revision, 0),
      published_collects_count: Map.get(interaction, :collects_count, 0),
      published_viewer_has_collected:
        Map.get(interaction, :published_viewer_has_collected, false),
      emotion_states:
        interaction
        |> Map.get(:emotions, [])
        |> Enum.reject(&(&1.emotion in [:upvote, :collect]))
        |> Enum.map(fn emotion ->
          %{
            type: emotion.emotion,
            revision: Map.get(emotion, :stats_revision, 0),
            published_count: emotion.count,
            viewer_has_reacted: emotion.viewer_has_reacted,
            published_viewer_has_reacted: Map.get(emotion, :published_viewer_has_reacted, false)
          }
        end),
      viewer_emotion: interaction.viewer_emotion
    }
  end

  defp article_inner_id(article) when is_map(article) do
    if Map.get(article, :__struct__) == Article do
      case Bindings.get(article, Map.get(article, :community)) do
        {:ok, %{inner_id: inner_id}} -> inner_id
        _ -> nil
      end
    else
      Map.get(article, :inner_id)
    end
  end

  @doc "登记各关系从当前 Fact 修复。"
  defdelegate rebuild_counts(article), to: CMS.Interactions.Maintenance

  @doc "Returns public Interaction presentation state for one Artiment."
  defdelegate public_state(artiment, opts \\ []), to: Query

  @doc "Returns batched public Interaction presentation state."
  defdelegate public_states(artiments, opts \\ []), to: Query

  @doc """
  Returns lightweight fixed counts keyed by Artiment identity.

  ## Examples

      Projection.counts([article, comment])

  """
  @spec counts([struct()]) :: map() | {:error, term()}
  defdelegate counts(artiments), to: Query

  @doc """
  Applies a changed report fact to derived read state.

  ## Examples

      Projection.add_report(article, actor)

  """
  @spec add_report(struct(), User.t()) :: {:ok, map()} | {:error, term()}
  defdelegate add_report(artiment, actor), to: Sync

  @doc """
  Removes a changed report fact from derived read state.

  ## Examples

      Projection.remove_report(article, actor)

  """
  @spec remove_report(struct(), User.t()) :: {:ok, map()} | {:error, term()}
  defdelegate remove_report(artiment, actor), to: Sync
end
