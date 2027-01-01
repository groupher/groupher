defmodule GroupherPressDiagnostic do
  @moduledoc false
  use GenServer
  @target :"test site manifest collects public Articles across more than one page"
  @repo [:groupher_server, :repo, :query]
  @pagi [:groupher, :pagi, :run]
  @settings [:groupher, :press_diagnostic, :settings]

  def init(_) do
    counters = :atomics.new(6, signed: false)
    id = {__MODULE__, make_ref()}
    started = System.monotonic_time(:microsecond)
    path = System.fetch_env!("PRESS_DIAG_PATH")

    :ok =
      apply(:telemetry, :attach_many, [
        id,
        [@repo, @pagi, @settings],
        &__MODULE__.record/4,
        {self(), counters, started}
      ])

    state = %{path: path, counters: counters, id: id, started: started, before: nil}

    emit(state, %{
      kind: :context,
      database: apply(GroupherServer.Repo, :config, [])[:database],
      system_pid: System.pid(),
      seed: ExUnit.configuration()[:seed],
      scope: :repo_global_observation
    })

    {:ok, state}
  end

  @doc false
  def record(@repo, times, meta, {pid, counters, started}) do
    :atomics.add(counters, 1, 1)

    for {key, index} <- [query_time: 2, queue_time: 3, decode_time: 4] do
      value = times[key]
      if is_integer(value) and value >= 0, do: :atomics.add(counters, index, value)
    end

    case meta[:result] do
      {:error, error} ->
        count = :atomics.add_get(counters, 5, 1)

        if count <= 1000 do
          pg = if is_map(error), do: Map.get(error, :postgres) || %{}, else: %{}

          klass =
            cond do
              is_struct(error, Postgrex.Error) -> :postgres
              is_struct(error, DBConnection.ConnectionError) -> :connection
              true -> :other
            end

          send(
            pid,
            {:observation,
             %{
               kind: :query_error,
               class: klass,
               sqlstate: token(pg[:pg_code], ~r/^[A-Z0-9]{5}$/),
               code: token(pg[:code], ~r/^[a-z_]{1,64}$/),
               query_us: micros(times[:query_time]),
               queue_us: micros(times[:queue_time]),
               at_us: System.monotonic_time(:microsecond) - started,
               press_window: :atomics.get(counters, 6) == 1
             }}
          )
        end

      _ ->
        :ok
    end
  end

  def record(@pagi, times, meta, {pid, counters, started}) do
    if :atomics.get(counters, 6) == 1 do
      send(
        pid,
        {:observation,
         %{
           kind: :pagination,
           result: token(meta[:result], ~r/^[a-z_]{1,64}$/),
           duration_us: micros(times[:duration]),
           count_us: micros(times[:count_duration]),
           query_count: times[:query_count],
           at_us: System.monotonic_time(:microsecond) - started
         }}
      )
    end
  end

  def record(@settings, _times, meta, {pid, _counters, started}) do
    row = %{
      kind: :settings,
      stage:
        if(meta[:stage] in [:before_fixture, :before_manifest], do: meta[:stage], else: :other),
      available: meta[:available] == true,
      at_us: System.monotonic_time(:microsecond) - started
    }

    row =
      if row.available do
        Map.merge(row, %{
          statement_timeout: token(meta[:statement_timeout], ~r/^\d+(ms|s|min|h|d)?$/),
          lock_timeout: token(meta[:lock_timeout], ~r/^\d+(ms|s|min|h|d)?$/),
          postgres_pid: meta[:postgres_pid]
        })
      else
        row
      end

    send(pid, {:observation, row})
  end

  def handle_info({:observation, row}, state) do
    emit(state, row)
    {:noreply, state}
  end

  def handle_cast({:test_started, %{name: @target} = test}, state) do
    :atomics.put(state.counters, 6, 1)
    emit(state, Map.merge(identity(test), %{kind: :target_start, at_us: elapsed(state)}))
    {:noreply, %{state | before: snapshot(state.counters)}}
  end

  def handle_cast({:test_finished, %{name: @target} = test}, state) do
    :atomics.put(state.counters, 6, 0)
    current = snapshot(state.counters)
    delta = Map.new(current, fn {key, value} -> {key, value - (state.before || current)[key]} end)

    emit(
      state,
      Map.merge(identity(test), %{
        kind: :target_finish,
        status: status(test.state),
        duration_us: test.time,
        repo_global_delta: delta,
        at_us: elapsed(state)
      })
    )

    {:noreply, state}
  end

  def handle_cast({:suite_finished, _}, state) do
    apply(:telemetry, :detach, [state.id])

    emit(state, %{
      kind: :suite_finish,
      seed: ExUnit.configuration()[:seed],
      totals: snapshot(state.counters),
      error_records_limit: 1000
    })

    {:noreply, state}
  end

  def handle_cast(_, state), do: {:noreply, state}
  defp status(nil), do: :passed
  defp status({:excluded, _}), do: :excluded
  defp status({:skipped, _}), do: :skipped
  defp status(_), do: :failed

  defp identity(test) do
    %{test: Atom.to_string(test.name), module: inspect(test.module), line: test.tags.line}
  end

  defp elapsed(state), do: System.monotonic_time(:microsecond) - state.started

  defp snapshot(c) do
    %{
      sql_count: :atomics.get(c, 1),
      query_us: micros(:atomics.get(c, 2)),
      queue_us: micros(:atomics.get(c, 3)),
      decode_us: micros(:atomics.get(c, 4)),
      error_count: :atomics.get(c, 5)
    }
  end

  defp micros(value) when is_integer(value) and value >= 0 do
    System.convert_time_unit(value, :native, :microsecond)
  end

  defp micros(_), do: 0
  defp token(nil, _), do: nil
  defp token(value, regex) when is_atom(value), do: token(Atom.to_string(value), regex)

  defp token(value, regex) when is_binary(value) do
    if Regex.match?(regex, value), do: value, else: nil
  end

  defp token(_, _), do: nil
  defp emit(state, row), do: File.write!(state.path, [JSON.encode!(row), "\n"], [:append])
end

Application.put_env(:groupher_server, :press_diagnostic, true, persistent: true)
