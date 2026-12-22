defmodule GroupherServer.CMS.Interactions.CommandResult do
  @moduledoc """
  Builds the stable result of an Interaction command after commit or receipt
  recovery.

      Reactions command result
        -> ArticleStats + private Projection
        -> stable Article reaction result

  Comment reactions reuse the Comment-owned response projection. ArticleStats
  and private Interaction state retain their independently observed revisions.
  """

  alias GroupherServer.{Accounts, CMS}
  alias Accounts.Model.User
  alias CMS.Comments.InteractionResponse
  alias CMS.ErrorCat, as: CmsErrorCat
  alias CMS.Model.{Article, Comment}
  alias CMS.Interactions.Projection

  @doc "Builds one public command result for its current viewer."
  @spec build({:ok, struct()} | {:error, term()}, User.t()) ::
          {:ok, map() | struct()} | {:error, term()}
  def build({:ok, %Comment{} = comment}, %User{} = viewer) do
    InteractionResponse.one(
      %{comment | preview_requested: comment.reaction_outcome == :changed},
      viewer,
      profile_refresh: :cached_only
    )
  end

  def build({:ok, article}, %User{} = viewer) do
    build_article(article, viewer, &viewer_interaction/2)
  end

  def build({:error, _reason} = error, %User{}), do: error

  @doc "Builds Post vote results using only the command viewer fields."
  def build_upvote({:ok, %Article{thread: :post} = article}, %User{} = viewer) do
    build_article(article, viewer, &Projection.post_command_state/2)
  end

  def build_upvote(result, %User{} = viewer), do: build(result, viewer)

  defp viewer_interaction(article, viewer) do
    case CMS.Interactions.viewer_state(article, viewer) do
      state when is_map(state) -> {:ok, state}
      {:error, _reason} = error -> error
      _ -> {:error, CmsErrorCat.command_result_unavailable()}
    end
  end

  defp build_article(article, viewer, read_interaction) do
    command_id = Map.get(article, :command_id)
    reaction_outcome = Map.get(article, :reaction_outcome)

    with command_id when is_binary(command_id) <- command_id,
         reaction_outcome when reaction_outcome in [:changed, :unchanged] <- reaction_outcome,
         {:ok, article_stats} <-
           CMS.ArticleStats.for_article(article, Map.get(article, :community)),
         {:ok, interaction} <- read_interaction.(article, viewer) do
      {:ok,
       %{
         command_id: command_id,
         reaction_outcome: reaction_outcome,
         preview_requested: reaction_outcome == :changed,
         article_stats: article_stats,
         interaction_state: CMS.Interactions.Projection.article_state(article_stats, interaction)
       }}
    else
      {:error, _reason} = error -> error
      _ -> {:error, CmsErrorCat.command_result_unavailable()}
    end
  end
end
