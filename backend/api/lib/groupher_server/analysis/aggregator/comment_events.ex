defmodule GroupherServer.Analysis.Aggregator.CommentEvents do
  @moduledoc """
  Reads top-level Post comment facts directly from their committed CMS outbox.

  The aggregation transaction locks the intents and acknowledges them with
  the hourly updates. The ordinary CMS delivery checkpoint is independent.

      CMS comment outbox -> Analysis batch lock -> hourly totals and participation -> acknowledgement
  """

  import Ecto.Query

  alias GroupherServer.{Accounts, Analysis, CMS, Repo}
  alias CMS.Model.{Article, Community}
  alias CMS.Outbox.Event
  alias Analysis.Model.MetricEvent

  def lock_pending(limit) do
    pending()
    |> order_by([event], asc: event.inserted_at, asc: event.id)
    |> limit(^limit)
    |> lock("FOR UPDATE SKIP LOCKED")
    |> Repo.all()
  end

  @doc "Freezes an anonymous participation key before removing the account association."
  def detach_account(user_id) do
    intents =
      from(e in pending(),
        where: e.data["actor_id"] == ^user_id and is_nil(e.data["analysis_participant_key"]),
        order_by: e.id,
        lock: "FOR UPDATE"
      )
      |> Repo.all()

    articles = article_ids(intents)

    intents
    |> Enum.filter(&MapSet.member?(articles, &1.resource_id))
    |> Enum.group_by(& &1.resource_id)
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.each(fn {article_id, events} ->
      {:ok, key} = Analysis.Participation.participant_key(article_id, user_id)

      for event <- events do
        data = Map.put(event.data, "analysis_participant_key", key)
        Repo.update_all(from(e in Event, where: e.id == ^event.id), set: [data: data])
      end
    end)

    {:ok, :pass}
  end

  def facts!([]), do: []

  def facts!(events) do
    actor_ids = Enum.map(events, & &1.data["actor_id"])
    community_ids = Enum.map(events, & &1.data["community_id"])

    articles = article_ids(events)
    actors = from(u in Accounts.Model.User, where: u.id in ^actor_ids, select: u.id) |> ids()
    communities = from(c in Community, where: c.id in ^community_ids, select: c.id) |> ids()

    surviving = Enum.filter(events, &MapSet.member?(articles, &1.resource_id))

    participant_keys =
      surviving
      |> Enum.reject(& &1.data["analysis_participant_key"])
      |> Enum.map(&{&1.resource_id, &1.data["actor_id"]})
      |> Enum.uniq()
      |> Enum.sort()
      |> Map.new(fn {article_id, actor_id} = key ->
        if MapSet.member?(actors, actor_id) do
          {:ok, participant_key} = Analysis.Participation.participant_key(article_id, actor_id)
          {key, participant_key}
        else
          {key, nil}
        end
      end)

    Enum.map(surviving, &fact!(&1, participant_keys, communities))
  end

  defp article_ids(events) do
    article_ids = Enum.map(events, & &1.resource_id)
    from(a in Article, where: a.id in ^article_ids, select: a.id) |> ids()
  end

  def acknowledge!([], _now), do: {:ok, :pass}

  def acknowledge!(events, now) do
    ids = Enum.map(events, & &1.id)

    Repo.update_all(from(e in Event, where: e.id in ^ids), set: [analysis_applied_at: now])
    {:ok, :pass}
  end

  defp fact!(event, participant_keys, communities) do
    data = event.data
    actor_id = data["actor_id"]
    community_id = data["community_id"]
    detached_key = data["analysis_participant_key"]
    participant_key = detached_key || participant_keys[{event.resource_id, actor_id}]
    {:ok, occurred_at, 0} = DateTime.from_iso8601(data["occurred_at"])

    %MetricEvent{
      operation_id: event.operation_ref,
      community_id: if(MapSet.member?(communities, community_id), do: community_id),
      binding_id: data["binding_id"],
      article_type: :post,
      article_id: event.resource_id,
      metric: :comment_created,
      actor_type: :all,
      user_id: if(participant_key && is_nil(detached_key), do: actor_id),
      participant_key: participant_key,
      fact_id: data["comment_id"],
      occurred_at: occurred_at
    }
  end

  defp pending do
    from(event in Event,
      where:
        event.event == "comment.post_created" and is_nil(event.analysis_applied_at) and
          fragment("? ->> 'binding_id' IS NOT NULL", event.data)
    )
  end

  defp ids(query), do: query |> Repo.all() |> MapSet.new()
end
