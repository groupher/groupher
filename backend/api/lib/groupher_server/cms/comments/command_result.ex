defmodule GroupherServer.CMS.Comments.CommandResult do
  @moduledoc """
  Builds the stable result of a Comment aggregate command after commit or
  receipt recovery.

      Comment command result
        -> ArticleStats public projection
        -> stable Comment mutation result

  A confirmed Post creation reuses the scoped article path and its stored
  participant previews. Other commands use the general ArticleStats reader.
  """

  alias GroupherServer.CMS
  alias CMS.Articles.ErrorCat, as: ArticleErrorCat
  alias CMS.Model.{Comment, Community}

  @doc "Builds one Comment mutation result from its canonical command result."
  @spec build({:ok, map()} | {:error, term()}) :: {:ok, map()} | {:error, term()}
  def build({:ok, %{comment: %Comment{}, article: article} = result}) do
    with %Community{} = community <- Map.get(result, :community) || Map.get(article, :community),
         {:ok, article_stats} <- CMS.ArticleStats.for_article(article, community) do
      {:ok, payload(result, article_stats)}
    else
      {:error, _reason} = error -> error
      _ -> {:error, ArticleErrorCat.binding_context_required()}
    end
  end

  def build({:error, _reason} = error), do: error

  @doc "Builds a result from the confirmed and publicly scoped top-level Post comment."
  def build_post_creation({:ok, %{comment: %Comment{}, article: article} = result}) do
    with {:ok, stats} <- CMS.ArticleStats.for_post_comment_result(article) do
      {:ok, payload(result, stats)}
    end
  end

  def build_post_creation({:error, _reason} = error), do: error

  defp payload(result, article_stats) do
    %{
      command_id: Map.fetch!(result, :command_id),
      comment: Map.fetch!(result, :comment),
      article_stats: article_stats
    }
  end
end
