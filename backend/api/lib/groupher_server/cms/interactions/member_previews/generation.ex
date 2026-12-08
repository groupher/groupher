defmodule GroupherServer.CMS.Interactions.MemberPreviews.Generation do
  @moduledoc """
  Visits existing physical projections in bounded pages during a writer cutover.
  Each list is compared with the worker's top-five fact query under its owner lock.
  Restarting the scan reuses pending batches and skips lists already published.

      cutover -> read projection keys -> compare current facts -> schedule changed lists
  """
  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Artiment.Matcher
  alias CMS.Interactions.{Config, MemberPreviews.Projection, MemberPreviews.Workflow}

  @page_size 100

  @doc "Schedules initial generation across supported Article and Comment projections."
  def run do
    Enum.reduce_while([:comment | Config.article_threads()], {:ok, :pass}, fn target, _ ->
      with {:ok, info} <- Matcher.match_interaction(target),
           {:ok, :pass} <- pages(info, :fixed, 0),
           {:ok, :pass} <- pages(info, :emotion, 0) do
        {:cont, {:ok, :pass}}
      else
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp pages(info, type, cursor) do
    schema = if type == :emotion, do: info.emotion_info_model, else: info.reaction_info_model

    query =
      from(r in schema,
        where: r.id > ^cursor,
        order_by: r.id,
        limit: @page_size,
        select: %{id: r.id, target: field(r, ^info.foreign_key)}
      )

    query = if type == :emotion, do: select_merge(query, [r], %{emotion: r.emotion}), else: query
    rows = Repo.all(query)

    with {:ok, :pass} <- schedule(info, rows) do
      if length(rows) == @page_size do
        pages(info, type, List.last(rows).id)
      else
        {:ok, :pass}
      end
    end
  end

  defp schedule(info, rows) do
    keys =
      for row <- rows, kind <- kinds(row, info), do: Projection.key(info, row.target, kind)

    Enum.reduce_while(keys, {:ok, :pass}, fn key, _ ->
      case Workflow.generate(key) do
        {:ok, _} -> {:cont, {:ok, :pass}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp kinds(%{emotion: emotion}, _) when not is_nil(emotion), do: [{:emotion, emotion}]
  defp kinds(_row, %{collection?: true}), do: [:upvote, :collect]
  defp kinds(_row, _info), do: [:upvote]
end
