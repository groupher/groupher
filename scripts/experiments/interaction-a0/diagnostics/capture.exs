defmodule InteractionA0.Diagnostics.Capture do
  @moduledoc """
  隔离VM内的详细归因采样，不用于正式吞吐窗口。
  SQL仅保存规范化语句、进程与源码栈，不保存参数、凭据或函数实参/返回值。
  """
  @modules [
    GroupherServer.Repo,
    GroupherServerWeb.Context,
    GroupherServerWeb.Middleware.Authorize,
    GroupherServerWeb.Middleware.FrontDesk,
    GroupherServer.CMS.FrontDesk.Article,
    GroupherServer.CMS.Gate,
    GroupherServer.CommandPipeline.Runner,
    GroupherServer.CommandPipeline.StageContext,
    GroupherServer.CMS.Command.Receipt.Runner,
    GroupherServer.CMS.Command.Receipt.Store,
    GroupherServer.CMS.Interactions.CommandResult,
    GroupherServer.CMS.ArticleStats,
    GroupherServer.CMS.Interactions.Projection.Query,
    GroupherServer.CMS.Interactions.Reactions.Upvote,
    InteractionA0.Boundary,
    InteractionA0.Diagnostics.Boundary,
    InteractionA0.Diagnostics.CommandResult,
    InteractionA0.Diagnostics.ArticleStats,
    InteractionA0.Diagnostics.ProjectionQuery,
    Absinthe.Plug,
    Absinthe.Phase.Document.Execution,
    Jason
  ]

  @connection_patterns [
    {DBConnection, :run, 3},
    {DBConnection, :transaction, 3},
    {DBConnection, :checkout, 3},
    {DBConnection, :checkout, 4},
    {DBConnection, :checkin, 1}
  ]

  def capture(label, run) do
    owner = self()
    tab = :ets.new(__MODULE__, [:public, :ordered_set])
    id = {__MODULE__, make_ref()}
    :ets.insert(tab, {:plan_count, 0})
    :ets.insert(tab, {:plans_enabled, System.get_env("D12_CAPTURE_PLANS") == "1"})
    tracer = spawn_link(fn -> trace_loop(tab) end)

    modules = Enum.filter(@modules, &Code.ensure_loaded?/1)

    for m <- modules do
      :erlang.trace_pattern({m, :_, :_}, [{:_, [], [{:return_trace}]}], [:local])
    end

    for pattern <- @connection_patterns do
      :erlang.trace_pattern(pattern, [{:_, [], [{:return_trace}]}], [:local])
    end

    :telemetry.attach_many(
      id,
      [[:groupher_server, :repo, :query], [:interaction_a0, :background_repo, :query]],
      &__MODULE__.query/4,
      {tab, owner}
    )

    started = System.monotonic_time()
    Process.put({__MODULE__, :marks}, tab)
    :persistent_term.put({__MODULE__, :marks}, tab)
    before_info = process_info()

    :erlang.trace(owner, true, [
      :call,
      :procs,
      :set_on_spawn,
      :monotonic_timestamp,
      {:tracer, tracer}
    ])

    try do
      result = run.()
      finished = System.monotonic_time()
      after_info = process_info()
      :erlang.trace(owner, false, [:all])
      ref = :erlang.trace_delivered(:all)

      receive do
        {:trace_delivered, :all, ^ref} -> :ok
      after
        5000 -> raise "trace flush timeout"
      end

      send(tracer, {:flush, self()})

      receive do
        {:flushed, ^tracer} -> :ok
      after
        5000 -> raise "trace collector timeout"
      end

      :telemetry.detach(id)

      events =
        :ets.tab2list(tab)
        |> Enum.flat_map(fn
          {key, event} when is_integer(key) -> [event]
          _ -> []
        end)

      plans = query_plans(tab)

      {result,
       %{
         collector_version: "v2-null-metrics-and-connection-trace",
         label: label,
         owner: inspect(owner),
         native_units_per_second: System.convert_time_unit(1, :second, :native),
         start_native: started,
         finish_native: finished,
         elapsed_us: micros(finished - started),
         process_before: before_info,
         process_after: after_info,
         events: events,
         plans: plans,
         instrumentation: "detailed call/return trace + Ecto telemetry; not normal throughput"
       }}
    after
      :erlang.trace(:all, false, [:all])
      for m <- modules, do: :erlang.trace_pattern({m, :_, :_}, false, [:local])
      for pattern <- @connection_patterns, do: :erlang.trace_pattern(pattern, false, [:local])
      :telemetry.detach(id)
      Process.delete({__MODULE__, :marks})
      :persistent_term.erase({__MODULE__, :marks})
      send(tracer, :stop)
      :ets.delete(tab)
    end
  end

  def mark(name) do
    if tab = Process.get({__MODULE__, :marks}) || :persistent_term.get({__MODULE__, :marks}, nil) do
      insert(tab, %{type: "mark", name: name, pid: inspect(self()), at: System.monotonic_time()})
    end

    {:ok, :marked}
  end

  def with_marks(run) do
    # 查询handler与mark使用同一ETS；本函数只为显式的checkout回调边界服务。
    run.()
  end

  def query(_event, times, meta, {tab, owner}) do
    {:dictionary, dictionary} = Process.info(self(), :dictionary)

    ancestry =
      Keyword.get(dictionary, :"$callers", []) ++ Keyword.get(dictionary, :"$ancestors", [])

    scope = if self() == owner or owner in ancestry, do: "request", else: "unattributed"
    sql = meta.query |> String.replace(~r/\s+/, " ") |> String.trim()
    normalized = String.replace(sql, ~r/(?:\$\d+|'(?:''|[^'])*'|\b\d+\b)/u, "?")
    {:current_stacktrace, frames} = Process.info(self(), :current_stacktrace)

    stack =
      Enum.flat_map(frames, fn {m, f, a, loc} ->
        if String.starts_with?(Atom.to_string(m), [
             "Elixir.GroupherServer",
             "Elixir.InteractionA0"
           ]) and m != __MODULE__ do
          [
            %{
              mfa: "#{inspect(m)}.#{f}/#{if is_integer(a), do: a, else: length(a)}",
              file: to_string(loc[:file] || ""),
              line: loc[:line]
            }
          ]
        else
          []
        end
      end)

    insert(tab, %{
      type: "sql",
      at: System.monotonic_time(),
      pid: inspect(self()),
      scope: scope,
      request_id: Logger.metadata()[:http_request_id],
      repo: inspect(meta[:repo]),
      diagnostic_role: Process.get(:d12_diagnostic_role),
      source: meta.source,
      sql: normalized,
      fingerprint: :crypto.hash(:sha256, normalized) |> Base.encode16(case: :lower),
      verb: sql |> String.split(" ", parts: 2) |> hd() |> String.upcase(),
      query_us: optional_micros(times[:query_time]),
      queue_us: optional_micros(times[:queue_time]),
      decode_us: optional_micros(times[:decode_time]),
      idle_us: optional_micros(times[:idle_time]),
      rows:
        case meta.result do
          {:ok, %{num_rows: n}} -> n
          _ -> nil
        end,
      backend_pid:
        case meta.result do
          {:ok, %{connection_id: connection_id}} -> connection_id
          _ -> nil
        end,
      error: match?({:error, _}, meta.result),
      stack: stack
    })
  end

  defp trace_loop(tab) do
    receive do
      {:trace_ts, pid, :call, {m, f, args}, at} ->
        if m == GroupherServer.Repo and f in [:all, :one] and args != [] and
             match?(%Ecto.Query{}, hd(args)) and
             :ets.lookup(tab, :plans_enabled) == [{:plans_enabled, true}] do
          n = :ets.update_counter(tab, :plan_count, 1)
          if n <= 40, do: :ets.insert(tab, {{:queryable, n}, hd(args)})
        end

        insert(tab, %{
          type: "call",
          pid: inspect(pid),
          at: at,
          mfa: "#{inspect(m)}.#{f}/#{length(args)}",
          stage:
            if(m == GroupherServer.CommandPipeline.StageContext and f == :run,
              do: args |> hd() |> to_string(),
              else: nil
            )
        })

        trace_loop(tab)

      {:trace_ts, pid, :return_from, {m, f, a}, _value, at} ->
        insert(tab, %{type: "return", pid: inspect(pid), at: at, mfa: "#{inspect(m)}.#{f}/#{a}"})
        trace_loop(tab)

      {:trace_ts, pid, :spawn, child, {m, f, args}, at} ->
        insert(tab, %{
          type: "spawn",
          pid: inspect(pid),
          child: inspect(child),
          at: at,
          mfa: "#{inspect(m)}.#{f}/#{if is_list(args), do: length(args), else: args}"
        })

        trace_loop(tab)

      {:flush, from} ->
        send(from, {:flushed, self()})
        trace_loop(tab)

      :stop ->
        :ok

      _ ->
        trace_loop(tab)
    end
  end

  defp insert(tab, value) do
    :ets.insert(tab, {System.unique_integer([:monotonic, :positive]), value})
  rescue
    ArgumentError -> false
  end

  defp query_plans(tab) do
    :ets.tab2list(tab)
    |> Enum.flat_map(fn
      {{:queryable, _}, query} -> [query]
      _ -> []
    end)
    |> Enum.uniq_by(fn query ->
      Ecto.Adapters.SQL.to_sql(:all, GroupherServer.Repo, query) |> elem(0)
    end)
    |> Enum.map(fn query ->
      {sql, _params} = Ecto.Adapters.SQL.to_sql(:all, GroupherServer.Repo, query)

      normalized =
        sql
        |> String.replace(~r/\s+/, " ")
        |> String.replace(~r/(?:\$\d+|'(?:''|[^'])*'|\b\d+\b)/u, "?")

      analyze = is_nil(query.lock)

      try do
        plan =
          Ecto.Adapters.SQL.explain(GroupherServer.Repo, :all, query,
            analyze: analyze,
            buffers: analyze,
            format: :map
          )

        %{
          fingerprint: :crypto.hash(:sha256, normalized) |> Base.encode16(case: :lower),
          sql: normalized,
          analyze: analyze,
          plan: plan,
          status: "collected",
          scope:
            "after request, outside all response timing; read-only query; locks use non-executing plan"
        }
      rescue
        error -> %{sql: normalized, status: "failed", error_type: inspect(error.__struct__)}
      end
    end)
  end

  defp process_info do
    Process.info(self(), [:reductions, :memory, :garbage_collection, :message_queue_len])
    |> Enum.map(fn
      {:garbage_collection, x} -> {:garbage_collection, Map.new(x)}
      x -> x
    end)
    |> Map.new()
  end

  defp optional_micros(nil), do: nil
  defp optional_micros(n), do: micros(n)

  defp micros(n), do: System.convert_time_unit(n, :native, :microsecond)
end
