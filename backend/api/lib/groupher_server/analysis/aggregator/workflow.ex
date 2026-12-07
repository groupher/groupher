defmodule GroupherServer.Analysis.Aggregator.Workflow do
  @moduledoc """
  Owns the bounded aggregation transaction and retry failure recording.

      Aggregator.Workflow.run
          -> transaction -> Aggregator.Persist
          -> rollback -> MetricEvent failure marker
  """

  alias GroupherServer.{Analysis, Repo}
  alias Analysis.{Config, MetricEvent}
  alias Analysis.Aggregator.Persist

  @doc """
  Aggregates one bounded batch and records failed event attempts.

  ## Examples

      Analysis.Aggregator.Workflow.run(100)
  """
  @spec run(pos_integer()) :: {:ok, non_neg_integer()} | {:error, term()}
  def run(limit \\ Config.aggregation_batch_size()) when is_integer(limit) and limit > 0 do
    case Repo.transaction(fn -> Persist.run_batch(limit) end) do
      {:ok, count} ->
        {:ok, count}

      {:error, {:aggregation_failed, event_ids, reason}} ->
        MetricEvent.record_failure(event_ids, reason)
        {:error, reason}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Drains each aggregation queue within its own batch limit.

  ## Examples

      Analysis.Aggregator.Workflow.drain(100, 3)
  """
  @spec drain(pos_integer(), pos_integer()) ::
          {:ok, non_neg_integer(), boolean()} | {:error, term()}
  def drain(
        limit \\ Config.aggregation_batch_size(),
        max_batches_per_queue \\ Config.aggregation_max_batches_per_queue()
      )
      when is_integer(limit) and limit > 0 and is_integer(max_batches_per_queue) and
             max_batches_per_queue > 0 do
    with {:ok, baseline_count} <-
           Repo.transact(fn -> Analysis.HourlySnapshots.observe_baselines!(limit) end),
         {:ok, emotion_count} <-
           Repo.transact(fn -> Analysis.EmotionBaselines.observe!(limit) end),
         {:ok, detached_count} <-
           Repo.transact(fn -> Analysis.HourlySnapshots.publish_detached!(limit) end),
         {:ok, event_count, event_pending?} <- do_drain(&run/1, limit, max_batches_per_queue, 0),
         {:ok, comment_count, comment_pending?} <-
           do_drain(&run_post_comments/1, limit, max_batches_per_queue, 0) do
      {:ok, event_count + comment_count,
       event_pending? or comment_pending? or baseline_count == limit or detached_count == limit or
         emotion_count == limit}
    end
  end

  defp run_post_comments(limit) do
    Repo.transact(fn -> {:ok, Persist.run_post_comment_batch(limit)} end)
  end

  defp do_drain(_run, _limit, 0, total), do: {:ok, total, true}

  defp do_drain(run_batch, limit, batches_left, total) do
    case run_batch.(limit) do
      {:ok, count} when count < limit -> {:ok, total + count, false}
      {:ok, count} -> do_drain(run_batch, limit, batches_left - 1, total + count)
      {:error, reason} -> {:error, reason}
    end
  end
end
