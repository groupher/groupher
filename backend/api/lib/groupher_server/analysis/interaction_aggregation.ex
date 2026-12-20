defmodule GroupherServer.Analysis.InteractionAggregation do
  @moduledoc """
  逐动作入账、规范目标小时净变化与周检查点修正。

      可靠 InteractionEvent -> 动作账本 -> 小时净变化 / 动作次数 / 参与身份
  """

  import Ecto.Query
  alias GroupherServer.{Analysis, CMS, Repo}
  alias Analysis.ArticleInsights.Calendar

  alias Analysis.Model.{
    ArticleHourlyMetric,
    ArticleParticipant,
    InteractionAction,
    InteractionBindingRedirect,
    InteractionCheckpoint,
    InteractionHour,
    InteractionProgress
  }

  alias CMS.Model.ArticleBinding

  @dimensions [:article_id, :type, :emotion, :bucket_started_at, :granularity]
  @progress_dimensions [:article_id, :type, :emotion]

  @doc "在消费者确认事务中去重动作、更新小时指标并登记迟到修正。"
  def record(events) when is_list(events) and length(events) <= 500 do
    now = DateTime.utc_now(:second)
    events = Enum.sort_by(events, & &1.id)
    {:ok, :pass} = Analysis.MetricArchive.lock_aggregation!()
    participants = participants(events)
    bindings = current_bindings(events)
    rows = Enum.map(events, &action(&1, participants, now))

    with {:ok, inserted} <- insert_actions(rows),
         fresh = Enum.filter(rows, &MapSet.member?(inserted, &1.event_id)),
         {:ok, :locked} <- lock_progress(fresh, now),
         {:ok, :aggregated} <- aggregate_hours(fresh, now),
         bound = binding_metrics(fresh, bindings),
         {:ok, :aggregated} <- aggregate_binding_metrics(bound, now),
         {:ok, _} <- aggregate_participation(bound, events),
         {:ok, _} <- invalidate_checkpoints(fresh, now) do
      {:ok, MapSet.size(inserted)}
    end
  end

  defp participants(events) do
    pairs =
      events
      |> Enum.reject(&is_nil(&1.identity_ref))
      |> Enum.map(&{&1.article_ref, &1.identity_ref})
      |> Enum.uniq()
      |> Enum.sort()

    rows =
      for {article_id, user_id} <- pairs,
          do: %{
            id: Ecto.UUID.generate(),
            listing_ref: Ecto.UUID.generate(),
            article_id: article_id,
            user_id: user_id,
            counted: false
          }

    Repo.insert_all(ArticleParticipant, rows,
      on_conflict: :nothing,
      conflict_target: [:article_id, :user_id]
    )

    case rows do
      [] ->
        %{}

      _ ->
        keys = Enum.map(rows, &Map.take(&1, [:article_id, :user_id]))

        Repo.all(
          from(p in ArticleParticipant,
            join: v in values(keys, %{article_id: Ecto.UUID, user_id: :integer}),
            on: p.article_id == v.article_id and p.user_id == v.user_id,
            where: is_nil(p.detached_at),
            select: {{p.article_id, p.user_id}, p.id}
          )
        )
        |> Map.new()
    end
  end

  @doc "在合并事务内将来源绑定与已有重定向归并到仍存在的目标。"
  def merge_binding_redirect(source, destination) do
    article_id =
      Repo.one!(from(b in ArticleBinding, where: b.id == ^destination, select: b.article_id))

    Repo.update_all(
      from(r in InteractionBindingRedirect, where: r.destination_binding_ref == ^source),
      set: [destination_binding_ref: destination]
    )

    Repo.insert_all(
      InteractionBindingRedirect,
      [
        %{
          source_binding_ref: source,
          destination_binding_ref: destination,
          article_id: article_id
        }
      ],
      conflict_target: [:source_binding_ref],
      on_conflict: {:replace, [:destination_binding_ref]}
    )

    {:ok, :pass}
  end

  defp current_bindings(events) do
    ids =
      events
      |> Enum.map(& &1.binding_ref)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()
      |> Enum.map(&%{source_ref: &1})

    case ids do
      [] ->
        %{}

      ids ->
        Repo.all(
          from(v in values(ids, %{source_ref: :integer}),
            left_join: r in InteractionBindingRedirect,
            on: r.source_binding_ref == v.source_ref,
            join: b in ArticleBinding,
            on: b.id == coalesce(r.destination_binding_ref, v.source_ref),
            select: {v.source_ref, {b.id, b.community_id}}
          )
        )
        |> Map.new()
    end
  end

  defp binding_metrics(rows, bindings) do
    Enum.flat_map(rows, fn row ->
      case Map.get(bindings, row.binding_ref) do
        {binding_ref, community_ref} ->
          [%{row | binding_ref: binding_ref, community_ref: community_ref}]

        nil ->
          []
      end
    end)
  end

  defp action(event, participants, now) do
    %{
      event_id: event.id,
      operation_ref: event.operation_ref,
      suboperation_ref: event.suboperation_ref,
      article_id: event.article_ref,
      article_thread: event.article_thread,
      target_type: Atom.to_string(event.target_type),
      target_ref: event.stable_target_ref,
      binding_ref: event.binding_ref,
      community_ref: event.community_ref,
      type: Atom.to_string(event.type),
      emotion: event.emotion,
      action: Atom.to_string(event.action),
      fact_ref: event.fact_ref,
      participant_key:
        event.participant_ref || Map.get(participants, {event.article_ref, event.identity_ref}),
      rule_version: event.rule_version,
      occurred_at: event.occurred_at,
      aggregated_at: now,
      inserted_at: now,
      updated_at: now
    }
  end

  defp insert_actions([]), do: {:ok, MapSet.new()}

  defp insert_actions(rows) do
    {_count, inserted} =
      Repo.insert_all(InteractionAction, rows,
        on_conflict: :nothing,
        conflict_target: [:event_id],
        returning: [:event_id]
      )

    ids = Enum.map(rows, & &1.event_id)

    fields = [
      :event_id,
      :operation_ref,
      :suboperation_ref,
      :article_id,
      :article_thread,
      :target_type,
      :target_ref,
      :binding_ref,
      :community_ref,
      :type,
      :emotion,
      :action,
      :fact_ref,
      :rule_version,
      :occurred_at
    ]

    actual =
      Repo.all(from(a in InteractionAction, where: a.event_id in ^ids, select: map(a, ^fields)))
      |> Map.new(&{&1.event_id, &1})

    if Enum.all?(rows, &(actual[&1.event_id] == Map.take(&1, fields))) do
      {:ok, MapSet.new(inserted, & &1.event_id)}
    else
      {:error, :interaction_action_identity_conflict}
    end
  end

  defp lock_progress([], _now), do: {:ok, :locked}

  defp lock_progress(rows, now) do
    progress =
      rows
      |> Enum.map(&Map.take(&1, @progress_dimensions))
      |> Enum.uniq()
      |> Enum.sort_by(&{&1.article_id, &1.type, &1.emotion})

    Repo.insert_all(
      InteractionProgress,
      Enum.map(progress, &Map.merge(&1, %{inserted_at: now, updated_at: now})),
      on_conflict: :nothing
    )

    locked =
      Repo.all(
        from(p in InteractionProgress,
          join: v in values(progress, %{article_id: Ecto.UUID, type: :string, emotion: :string}),
          on: p.article_id == v.article_id and p.type == v.type and p.emotion == v.emotion,
          order_by: [p.article_id, p.type, p.emotion],
          select: p,
          lock: "FOR UPDATE"
        )
      )

    floors =
      Map.new(locked, &{{&1.article_id, &1.type, &1.emotion}, &1.retained_from})

    cond do
      length(locked) != length(progress) ->
        {:error, :interaction_analysis_progress_missing}

      Enum.any?(rows, fn row ->
        floor = floors[{row.article_id, row.type, row.emotion}]
        floor && DateTime.before?(row.occurred_at, floor)
      end) ->
        {:error, :interaction_action_before_retained_history}

      true ->
        {:ok, :locked}
    end
  end

  defp aggregate_hours([], _now), do: {:ok, :aggregated}

  defp aggregate_hours(rows, now) do
    attrs =
      rows
      |> Enum.group_by(
        &{&1.article_id, &1.type, &1.emotion, Calendar.floor(&1.occurred_at, :hour)}
      )
      |> Enum.sort_by(&elem(&1, 0))
      |> Enum.map(fn {{article_id, type, emotion, hour}, actions} ->
        adds = Enum.count(actions, &(&1.action == "add"))
        removes = Enum.count(actions, &(&1.action == "remove"))

        %{
          article_id: article_id,
          type: type,
          emotion: emotion,
          bucket_started_at: hour,
          adds: adds,
          removes: removes,
          net: adds - removes,
          inserted_at: now,
          updated_at: now
        }
      end)

    conflict =
      from(h in InteractionHour,
        update: [
          set: [
            adds: h.adds + fragment("EXCLUDED.adds"),
            removes: h.removes + fragment("EXCLUDED.removes"),
            net: h.net + fragment("EXCLUDED.net"),
            updated_at: ^now
          ]
        ]
      )

    Repo.insert_all(InteractionHour, attrs, conflict_target: @dimensions, on_conflict: conflict)
    {:ok, :aggregated}
  end

  defp aggregate_binding_metrics(rows, now) do
    attrs =
      rows
      |> Enum.reject(&is_nil(&1.binding_ref))
      |> Enum.group_by(
        &{&1.article_id, &1.article_thread, &1.binding_ref, &1.community_ref,
         Calendar.floor(&1.occurred_at, :hour), &1.type, &1.action, &1.emotion}
      )
      |> Enum.sort_by(&elem(&1, 0))
      |> Enum.map(fn {{article_id, thread, binding, community, hour, type, action, emotion},
                      grouped} ->
        %{
          article_id: article_id,
          article_type: String.to_existing_atom(thread),
          binding_id: binding,
          community_id: community,
          bucket_started_at: hour,
          metric: metric(type, action),
          actor_type: :all,
          is_authenticated: false,
          policy_version: 0,
          emotion: if(emotion == "fixed", do: "", else: emotion),
          value: length(grouped),
          inserted_at: now,
          updated_at: now
        }
      end)

    conflict =
      from(h in ArticleHourlyMetric,
        update: [set: [value: h.value + fragment("EXCLUDED.value"), updated_at: ^now]]
      )

    Repo.insert_all(ArticleHourlyMetric, attrs,
      conflict_target: Analysis.MetricArchive.dimensions(),
      on_conflict: conflict
    )

    {:ok, :aggregated}
  end

  defp aggregate_participation(rows, events) do
    sources = Map.new(events, &{&1.id, &1})

    metrics =
      for row <- rows,
          row.binding_ref && row.participant_key && row.action == "add" &&
            row.type in ["upvote", "emotion"],
          do: %{
            article_id: row.article_id,
            binding_id: row.binding_ref,
            community_id: row.community_ref,
            metric: metric(row.type, row.action),
            occurred_at: row.occurred_at,
            participant_key: row.participant_key,
            user_id: sources[row.event_id].identity_ref,
            fact_id: fact_id(row.fact_ref),
            emotion: if(row.emotion == "fixed", do: nil, else: row.emotion)
          }

    Analysis.Participation.aggregate!(metrics)
  end

  defp metric("upvote", "add"), do: :upvote_added
  defp metric("upvote", "remove"), do: :upvote_removed
  defp metric("emotion", "add"), do: :emotion_added
  defp metric("emotion", "remove"), do: :emotion_removed
  defp metric("collect", "add"), do: :collect_added
  defp metric("collect", "remove"), do: :collect_removed

  defp fact_id(ref) do
    case String.split(ref, "/", parts: 2) do
      [_, id] ->
        case Integer.parse(id) do
          {parsed, ""} -> parsed
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp invalidate_checkpoints([], _now), do: {:ok, :clean}

  defp invalidate_checkpoints(rows, now) do
    earliest =
      rows
      |> Enum.group_by(&{&1.article_id, &1.type, &1.emotion})
      |> Enum.map(fn {{id, type, emotion}, actions} ->
        hour =
          actions
          |> Enum.min_by(& &1.occurred_at, DateTime)
          |> Map.fetch!(:occurred_at)
          |> Calendar.floor(:hour)

        %{article_id: id, type: type, emotion: emotion, dirty_from: hour}
      end)

    types = %{article_id: Ecto.UUID, type: :string, emotion: :string, dirty_from: :utc_datetime}

    Repo.delete_all(
      from(c in InteractionCheckpoint,
        join: v in values(earliest, types),
        on: c.article_id == v.article_id and c.type == v.type and c.emotion == v.emotion,
        where: c.cutoff_at > v.dirty_from
      )
    )

    Repo.update_all(
      from(p in InteractionProgress,
        join: v in values(earliest, types),
        on: p.article_id == v.article_id and p.type == v.type and p.emotion == v.emotion,
        update: [
          set: [
            dirty_from: fragment("LEAST(?, ?)", p.dirty_from, v.dirty_from),
            failure_reason: nil,
            updated_at: ^now
          ],
          inc: [generation: 1]
        ]
      ),
      []
    )

    {:ok, :dirty}
  end
end
