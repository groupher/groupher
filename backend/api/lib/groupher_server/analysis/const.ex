defmodule GroupherServer.Analysis.Const do
  @moduledoc """
  Closed vocabulary for Analysis metric events and dimensions.

      producer action -> Analysis.Const vocabulary -> MetricEvent / query
  """

  @metrics [
    :article_view,
    :upvote_added,
    :upvote_removed,
    :collect_added,
    :collect_removed,
    :emotion_added,
    :emotion_removed,
    :comment_created,
    :comment_deleted
  ]

  @doc """
  Returns the supported business metric names.

  ## Examples

      Analysis.Const.metrics()
  """
  @spec metrics() :: [atom()]
  def metrics, do: @metrics

  @doc "Raw metric producers remain responsible for views and comments; reactions use InteractionEvent."
  def raw_metrics, do: [:article_view, :comment_created, :comment_deleted]

  @doc """
  Returns actor types plus the non-actor all aggregate dimension.

  ## Examples

      Analysis.Const.actor_dimensions()
  """
  @spec actor_dimensions() :: [atom()]
  def actor_dimensions, do: GroupherServer.RequestActor.const_actor_types() ++ [:all]
end
