defmodule GroupherServer.Performance.SqlCapture do
  @moduledoc """
  在隔离场景中采集请求窗口内的 Ecto 查询。

  ExUnit 采样单个 GraphQL 操作。专属 CI 的 HTTP 入口给并行 SSR 操作建立独立窗口。
  关联进程内的 SQL 仍归属于对应请求。

      ExUnit / CI endpoint
        -> GraphQL request window
        -> Ecto Telemetry -> redacted sample
  """

  @event [:groupher_server, :repo, :query]
  @window_key {__MODULE__, :window}
  @statements ~w(SELECT INSERT UPDATE DELETE WITH)
  @transactions ~w(BEGIN COMMIT ROLLBACK SAVEPOINT RELEASE)
  @preview_relations ~w(interaction_member_previews interaction_consumer_progress)

  def capture(request_id, operation, run) do
    with_window(request_id, operation, fn window ->
      result = run.()
      {result, evidence(window, result)}
    end)
  end

  def with_window(request_id, operation, run) do
    table = :ets.new(__MODULE__, [:public, :duplicate_bag])
    owner = self()
    id = {__MODULE__, owner}
    started = System.monotonic_time()
    :ok = :telemetry.attach(id, @event, &__MODULE__.record/4, {table, owner})
    Process.put(@window_key, true)

    try do
      run.(%{table: table, started: started, request_id: request_id, operation: operation})
    after
      Process.delete(@window_key)
      :telemetry.detach(id)
      :ets.delete(table)
    end
  end

  def evidence(window, response) do
    elapsed = System.monotonic_time() - window.started
    events = :ets.tab2list(window.table)
    unknown = Enum.count(events, fn {scope, _} -> scope == :unattributed end)

    queries =
      events
      |> Enum.flat_map(fn
        {:request, query} -> [query]
        _ -> []
      end)
      |> Enum.sort_by(& &1.sequence)

    status =
      cond do
        unknown > 0 or queries == [] -> "collection-failed"
        not valid_response?(response) or Enum.any?(queries, & &1.error) -> "execution-failed"
        true -> "collected"
      end

    %{
      requestId: window.request_id,
      operation: window.operation,
      status: status,
      unattributed: unknown,
      windowNative: [window.started, window.started + elapsed],
      elapsedUs: micros(elapsed),
      queries: Enum.map(queries, &Map.delete(&1, :binding)),
      repeatedQueries: repeated_queries(queries)
    }
  end

  def counts(queries) do
    %{
      "sql-count" => Enum.count(queries, &(&1.verb in @statements)),
      "author-query-growth" =>
        Enum.count(queries, &(&1.source == "users" and &1.verb == "SELECT")),
      "select-count" => Enum.count(queries, &(&1.verb == "SELECT")),
      "transactions" => Enum.count(queries, &(&1.verb in @transactions)),
      "query-us" => Enum.sum_by(queries, & &1.queryUs),
      "queue-us" => Enum.sum_by(queries, & &1.queueUs),
      "decode-us" => Enum.sum_by(queries, & &1.decodeUs),
      "rows" => Enum.sum_by(queries, &(&1.rows || 0))
    }
  end

  def fingerprints(queries) do
    queries
    |> Enum.frequencies_by(&{&1.source, &1.fingerprint})
    |> Enum.map(fn {{source, fingerprint}, count} ->
      %{source: source, fingerprint: fingerprint, count: count}
    end)
    |> Enum.sort_by(&{&1.source, &1.fingerprint})
  end

  defp repeated_queries(queries) do
    queries
    |> Enum.filter(&(&1.verb in @statements))
    |> Enum.group_by(&{&1.source, &1.verb, &1.fingerprint})
    |> Enum.map(fn {{source, verb, fingerprint}, rows} ->
      bindings = Enum.map(rows, & &1.binding)

      %{
        source: source,
        verb: verb,
        fingerprint: fingerprint,
        count: length(rows),
        distinctBindings: if(nil in bindings, do: nil, else: length(Enum.uniq(bindings))),
        queryUs: Enum.sum_by(rows, & &1.queryUs)
      }
    end)
    |> Enum.sort_by(&{&1.source, &1.verb, &1.fingerprint})
  end

  def record(_event, times, meta, {table, owner}) do
    {:dictionary, dictionary} = Process.info(self(), :dictionary)

    ancestry =
      Keyword.get(dictionary, :"$callers", []) ++ Keyword.get(dictionary, :"$ancestors", [])

    # Process names in $ancestors are not request owners. An unrelated request
    # with its own active window is isolated. All remaining SQL poisons the sample.
    cond do
      self() == owner or owner in ancestry ->
        safe_insert(table, {:request, query_record(times, meta, self() == owner)})

      Process.get(@window_key) == true or Enum.any?(ancestry, &window_owner?/1) ->
        {:ok, :separate_window}

      true ->
        safe_insert(table, {:unattributed, nil})
    end
  end

  def digest(value), do: :crypto.hash(:sha256, value) |> Base.encode16(case: :lower)

  defp window_owner?(pid) when is_pid(pid) do
    case Process.info(pid, :dictionary) do
      {:dictionary, values} -> List.keyfind(values, @window_key, 0) == {@window_key, true}
      nil -> false
    end
  end

  defp window_owner?(_name), do: false

  defp safe_insert(table, row) do
    {:ok, :ets.insert(table, row)}
  rescue
    # Telemetry can take a handler snapshot just before another owner detaches.
    ArgumentError -> {:ok, :closed_window}
  end

  defp query_record(times, meta, owner?) do
    sql = meta.query |> String.replace(~r/\s+/, " ") |> String.trim()
    normalized = String.replace(sql, ~r/(?:\$\d+|'(?:''|[^'])*'|\b\d+\b)/u, "?")

    record = %{
      sequence: System.unique_integer([:positive, :monotonic]),
      completedNative: System.monotonic_time(),
      fingerprint: digest(normalized),
      binding: binding_digest(Map.get(meta, :params)),
      origin: if(owner?, do: "request", else: "child"),
      source: meta.source,
      previewRelations: Enum.filter(@preview_relations, &String.contains?(normalized, &1)),
      verb: sql |> String.split(" ", parts: 2) |> hd() |> String.upcase(),
      queryUs: micros(Map.get(times, :query_time, 0)),
      queueUs: micros(Map.get(times, :queue_time, 0)),
      decodeUs: micros(Map.get(times, :decode_time, 0)),
      rows: result_rows(meta.result),
      error: match?({:error, _}, meta.result)
    }

    if System.get_env("SCENARIO_SQL_ATTRIBUTION") == "1" do
      {:current_stacktrace, frames} = Process.info(self(), :current_stacktrace)

      caller =
        Enum.find_value(frames, fn {module, function, arity, _location} ->
          if module != __MODULE__ and
               String.starts_with?(Atom.to_string(module), "Elixir.GroupherServer.") do
            "#{inspect(module)}.#{function}/#{if(is_integer(arity), do: arity, else: length(arity))}"
          end
        end)

      Map.merge(record, %{caller: caller, normalizedSql: normalized})
    else
      record
    end
  end

  defp binding_digest(params) when is_list(params), do: digest(:erlang.term_to_binary(params))
  defp binding_digest(_params), do: nil

  defp result_rows({:ok, %{num_rows: rows}}), do: rows
  defp result_rows(_result), do: nil

  defp valid_response?(%{"errors" => errors}) when errors != [], do: false
  defp valid_response?(%{"data" => data}) when is_map(data), do: true
  defp valid_response?({:ok, _result}), do: true
  defp valid_response?(_result), do: false

  defp micros(value), do: System.convert_time_unit(value, :native, :microsecond)
end
