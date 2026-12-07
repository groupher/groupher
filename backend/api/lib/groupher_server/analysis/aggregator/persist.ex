defmodule GroupherServer.Analysis.Aggregator.Persist do
  @moduledoc """
  Owns metric-event locking, hourly upserts and aggregate acknowledgements.

  Persist runs inside the caller-owned aggregation transaction and never opens
  another transaction.

      pending MetricEvent rows -> aggregate upsert -> aggregated_at ack
  """

  import Ecto.Query

  alias GroupherServer.{Analysis, Repo}
  alias Analysis.Aggregator.CommentEvents
  alias Analysis.Model.{ArticleHourlyMetric, MetricEvent}

  @doc """
  Aggregates one locked batch of pending metric events.

  ## Examples

      Analysis.Aggregator.Persist.run_batch(100)
  """
  @spec run_batch(pos_integer()) :: non_neg_integer()
  def run_batch(limit) when is_integer(limit) and limit > 0 do
    lock_aggregation!()
    events = lock_pending(limit)

    try do
      aggregate_events(events, [])
    rescue
      exception ->
        Repo.rollback({:aggregation_failed, Enum.map(events, & &1.id), exception})
    end
  end

  @doc """
  Aggregates one bounded batch of Post comment intents independently of the raw event queue.

  ## Examples

      Repo.transact(fn -> {:ok, Persist.run_post_comment_batch(100)} end)
  """
  def run_post_comment_batch(limit) do
    lock_aggregation!()
    intents = CommentEvents.lock_pending(limit)

    try do
      aggregate_events([], intents)
    rescue
      exception ->
        Repo.rollback(
          {:comment_aggregation_failed, Enum.map(intents, & &1.id),
           Exception.format(:error, exception, __STACKTRACE__)}
        )
    end
  end

  # Shared batches may run concurrently; metric scope moves take the exclusive form.
  defp lock_aggregation! do
    Repo.query!("SELECT pg_advisory_xact_lock_shared(2026101110001)")
  end

  defp lock_pending(limit) do
    from(event in MetricEvent,
      where: is_nil(event.aggregated_at),
      order_by: [asc: event.inserted_at],
      limit: ^limit,
      lock: "FOR UPDATE SKIP LOCKED"
    )
    |> Repo.all()
  end

  defp aggregate_events([], []), do: 0

  defp aggregate_events(events, comment_intents) do
    now = DateTime.utc_now(:second)
    comments = CommentEvents.facts!(comment_intents)

    bound_events =
      Enum.filter(events, &(not is_nil(&1.binding_id) and not is_nil(&1.community_id)))

    (bound_events ++ Enum.filter(comments, & &1.community_id))
    |> Enum.group_by(&aggregate_key/1)
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.each(fn {
                      {community_id, binding_id, article_type, article_id, bucket, metric,
                       actor_type, is_authenticated, policy_version, emotion},
                      grouped_events
                    } ->
      value = Enum.reduce(grouped_events, 0, &(&1.value + &2))

      attrs = %{
        community_id: community_id,
        binding_id: binding_id,
        article_type: article_type,
        article_id: article_id,
        bucket_started_at: bucket,
        metric: metric,
        actor_type: actor_type,
        is_authenticated: is_authenticated,
        policy_version: policy_version,
        emotion: emotion,
        value: value,
        inserted_at: now,
        updated_at: now
      }

      Repo.insert_all(ArticleHourlyMetric, [attrs],
        on_conflict: [inc: [value: value], set: [updated_at: now]],
        conflict_target: Analysis.MetricArchive.dimensions()
      )
    end)

    Analysis.Participation.aggregate!(bound_events ++ comments)
    Analysis.HourlySnapshots.publish!(events)
    ids = Enum.map(events, & &1.id)

    Repo.update_all(
      from(event in MetricEvent, where: event.id in ^ids),
      set: [aggregated_at: now, last_error: nil]
    )

    CommentEvents.acknowledge!(comment_intents, now)
    length(events) + length(comment_intents)
  end

  defp aggregate_key(event) do
    {
      event.community_id,
      event.binding_id,
      event.article_type,
      event.article_id,
      hour_start(event.occurred_at),
      event.metric,
      event.actor_type,
      event.is_authenticated,
      event.policy_version,
      Map.get(event, :emotion) || ""
    }
  end

  defp hour_start(%DateTime{} = datetime) do
    DateTime.from_unix!(div(DateTime.to_unix(datetime), 3600) * 3600)
  end
end
