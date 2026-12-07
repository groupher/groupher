defmodule GroupherServer.Analysis.ErrorCat do
  @moduledoc """
  Declares frontend-visible reasons a requested interaction report cannot be served.

      Article Insights -> report validation -> GraphQL error extensions
  """
  use GroupherServer.ErrorCat, namespace: {:analysis}

  error(:outside_coverage, code: 6401)
  error(:range_too_large, code: 6402)
  error(:invalid_filter, code: 6403)
  error(:metric_unavailable, code: 6404)

  @doc "Maps report validation failures while preserving structured Gate and pagination errors."
  def report_result({:error, :participation_outside_coverage}), do: {:error, outside_coverage()}
  def report_result({:error, :insights_range_too_large}), do: {:error, range_too_large()}

  def report_result({:error, :article_hourly_upvotes_unavailable}) do
    {:error, metric_unavailable()}
  end

  def report_result({:error, reason})
      when reason in [
             :invalid_insights_metric,
             :invalid_insights_range,
             :insights_unaligned_range,
             :invalid_insights_interval,
             :insights_emotion_required,
             :invalid_insights_emotion,
             :invalid_insights_actor_type,
             :invalid_insights_authentication_filter,
             :article_insights_community_required
           ] do
    {:error, invalid_filter(%{filter_error: reason})}
  end

  def report_result(result), do: result
end
