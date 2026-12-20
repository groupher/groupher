defmodule InteractionA0.P42Publication.Coverage do
  @moduledoc """
  有界内存证据。以外层事务成功及 COMMIT telemetry 界定覆盖，原始批次保留实际身份。
  收集结束后再按固定采样命令关联，不在业务路径查询或写盘。
  """
  @key {__MODULE__, :transaction}
  @table __MODULE__

  def now, do: System.monotonic_time(:microsecond)

  def start(limit \\ 25_000) do
    :ets.new(@table, [:named_table, :public, :ordered_set, write_concurrency: true])
    :ets.insert(@table, [{:sequence, 0}, {:dropped, 0}, {:collector_us, 0}, {:limit, limit}])

    events =
      for repo <- [GroupherServer.Repo, InteractionA0.BackgroundRepo],
          do: Keyword.fetch!(repo.config(), :telemetry_prefix) ++ [:query]

    :ok = :telemetry.attach_many(__MODULE__, Enum.uniq(events), &__MODULE__.query/4, nil)
  end

  def stop do
    :telemetry.detach(__MODULE__)
    if :ets.whereis(@table) != :undefined, do: :ets.delete(@table)
  end

  def rows do
    :ets.tab2list(@table)
    |> Enum.flat_map(fn
      {id, row} when is_integer(id) -> [Map.put(row, :sequence, id)]
      _ -> []
    end)
  end

  def dropped, do: :ets.lookup_element(@table, :dropped, 2)
  def collector_us, do: :ets.lookup_element(@table, :collector_us, 2)

  def transaction(role, opts, run) do
    if :ets.whereis(@table) == :undefined do
      run.()
    else
      Process.put(@key, %{
        role: role,
        scope: opts[:scope],
        job: opts[:job],
        job_started: opts[:job_started],
        targets_claimed: opts[:targets_claimed],
        entered_us: now(),
        payload: nil,
        commit: nil,
        source_insert: false
      })

      try do
        result = run.()
        row = Process.get(@key)

        cond do
          match?({:ok, _}, result) and row.payload != nil and row.commit != nil ->
            save(Map.merge(row, %{returned_us: now()}))

          row.payload != nil ->
            save(%{
              role: :attempt,
              consumer: role,
              scope: row.scope,
              job: row.job,
              returned_us: now(),
              outcome: if(match?({:ok, _}, result), do: :missing_commit, else: :failed)
            })

          true ->
            :ok
        end

        result
      after
        Process.delete(@key)
      end
    end
  end

  # Call at the original lane's zero-based sample indices, before the real request.
  def request(scope, command, lane, index, run) do
    if rem(index, 100) == 0 and :ets.whereis(@table) != :undefined do
      Process.put(@key, %{
        role: :request,
        scope: scope,
        command: command,
        lane: lane,
        index: index,
        entered_us: now(),
        commit: nil,
        source_insert: false
      })

      try do
        result = run.()

        save(
          Map.merge(Process.get(@key), %{
            returned_us: now(),
            successful: match?(%{ok: true}, result)
          })
        )

        result
      after
        Process.delete(@key)
      end
    else
      run.()
    end
  end

  def note(payload), do: update(&Map.merge(&1, %{payload: payload, prepared_us: now()}))
  def stage(name), do: update(&Map.put(&1, name, now()))

  def query(_, measurements, metadata, _) do
    if row = Process.get(@key) do
      entered = now()
      statement = String.trim_leading(metadata.query || "")
      finish = now()
      query_us = time(measurements[:query_time])
      queue_us = time(measurements[:queue_time])

      update(fn state ->
        Map.merge(state, %{
          sql_count: Map.get(state, :sql_count, 0) + 1,
          sql_query_us: Map.get(state, :sql_query_us, 0) + (query_us || 0),
          sql_queue_us: Map.get(state, :sql_queue_us, 0) + (queue_us || 0)
        })
      end)

      cond do
        statement in ["BEGIN", "begin"] ->
          update(
            &Map.merge(&1, %{
              begin_returned_us: finish,
              begin_query_us: query_us,
              begin_queue_us: queue_us
            })
          )

        row.role == :request and
            String.starts_with?(statement, "INSERT INTO \"a0_boundary_events\"") ->
          update(&Map.merge(&1, %{source_insert: true, prepared_us: finish}))

        statement in ["ROLLBACK", "rollback"] ->
          update(&Map.merge(&1, %{commit: nil, source_insert: false}))

        statement in ["COMMIT", "commit"] and (row.role != :request or row.source_insert) ->
          if match?({:ok, _}, metadata.result) do
            update(
              &Map.put(&1, :commit, %{
                earliest_us: row[:prepared_us],
                estimated_start_us: if(query_us, do: finish - query_us),
                latest_us: finish,
                query_us: query_us
              })
            )
          end

        true ->
          :ok
      end

      update(
        &Map.update(&1, :telemetry_us, now() - entered, fn total -> total + now() - entered end)
      )
    end
  end

  defp time(nil), do: nil
  defp time(value), do: System.convert_time_unit(value, :native, :microsecond)

  defp update(fun) do
    if row = Process.get(@key), do: Process.put(@key, fun.(row))
    :ok
  end

  defp save(row) do
    entered = now()
    seq = :ets.update_counter(@table, :sequence, 1)

    if seq <= :ets.lookup_element(@table, :limit, 2) do
      :ets.insert(@table, {seq, row})
    else
      :ets.update_counter(@table, :dropped, 1)
    end

    :ets.update_counter(@table, :collector_us, now() - entered)
    :ok
  end

  @doc "按实际 event ID、目标 generation 和提交凭证关联，允许回调乱序。"
  def correlate(rows, identities) do
    dispatches =
      for %{role: :dispatch, payload: %{events: events}} = row <- rows,
          {event, article, generation} <- events,
          do: {event, {row, article, generation}}

    stats =
      for %{role: :stats, payload: %{events: events}} = row <- rows,
          event <- events,
          do: {event, row}

    preview = Enum.group_by(Enum.filter(rows, &(&1.role == :preview)), & &1.payload.article)
    dispatches = Enum.group_by(dispatches, &elem(&1, 0), &elem(&1, 1))
    stats = Enum.group_by(stats, &elem(&1, 0), &elem(&1, 1))

    request_counts =
      rows |> Enum.filter(&(&1.role == :request)) |> Enum.frequencies_by(& &1.command)

    for %{role: :request} = request <- rows do
      identity = Map.get(identities, request.command)
      event = if identity, do: identity.source_id
      ds = Map.get(dispatches, event, [])
      ss = Map.get(stats, event, [])

      {dispatch, generation, ps} =
        case ds do
          [{d, article, generation}] ->
            candidates =
              Map.get(preview, article, []) |> Enum.filter(&(&1.payload.generation >= generation))

            {d, generation, Enum.sort_by(candidates, & &1.payload.generation)}

          _ ->
            {nil, nil, []}
        end

      s = if length(ss) == 1, do: hd(ss)
      p = List.first(ps)

      %{
        request: request,
        event: event,
        identity: identity,
        dispatch: dispatch,
        generation: generation,
        stats: s,
        preview: p,
        duplicates: %{
          dispatch: max(0, length(ds) - 1),
          stats: max(0, length(ss) - 1),
          preview:
            if(p,
              do: Enum.count(ps, &(&1.payload.generation == p.payload.generation)) - 1,
              else: 0
            ),
          request: Map.fetch!(request_counts, request.command) - 1
        },
        stats_bounds_us: bounds(request, s),
        preview_bounds_us: bounds(request, p),
        stats_request_start_bounds_us: from_start(request, s),
        preview_request_start_bounds_us: from_start(request, p),
        stats_request_return_bounds_us: from_return(request, s),
        preview_request_return_bounds_us: from_return(request, p),
        outcome:
          if((request.successful and event) && dispatch && s && p && request.commit,
            do: :covered,
            else: :unresolved
          ),
        anomaly:
          if(s && p && dispatch && request.commit,
            do:
              not ordered?(request, dispatch) or not ordered?(dispatch, s) or
                not ordered?(dispatch, p),
            else: nil
          )
      }
    end
  end

  defp bounds(%{commit: %{earliest_us: a, latest_us: b}}, %{
         commit: %{earliest_us: c, latest_us: d}
       })
       when is_integer(a) and is_integer(c), do: %{lower: max(0, c - b), upper: d - a}

  defp bounds(_, _), do: nil

  defp ordered?(%{commit: %{earliest_us: a}}, %{commit: %{latest_us: b}}), do: a <= b
  defp ordered?(_, _), do: false

  defp from_start(request, publication), do: elapsed_bounds(request.entered_us, publication)
  defp from_return(request, publication), do: elapsed_bounds(request.returned_us, publication)

  defp elapsed_bounds(at, %{commit: %{earliest_us: a, latest_us: b}}) when is_integer(a),
    do: %{lower: a - at, upper: b - at}

  defp elapsed_bounds(_, _), do: nil
end
