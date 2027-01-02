defmodule ResolverPrecision.Trace do
  @moduledoc "独立实验。只采集身份、调用位置和计数，按严格单调时间重放跨进程事件。"
  @setup {ExUnit.Runner, :exec_test_setup, 2}
  @body {ExUnit.Runner, :exec_test, 2}
  @all {ExUnit.Runner, :run_setup_all, 4}
  @finished {ExUnit.EventManager, :test_finished, 2}
  @service {:gen_server, :try_handle_call, 4}
  @flags [:call, :arity, :procs, :strict_monotonic_timestamp]

  def start(targets) do
    for module <- [ExUnit.Runner, ExUnit.EventManager, :gen_server | targets],
        do: Code.ensure_loaded!(module)

    root = File.cwd!()
    collector = spawn_link(fn -> collect([], root) end)
    session = :trace.session_create(:resolver_precision, collector, [])

    for mfa <- [@setup, @body, @all, @finished] do
      args = if mfa in [@all, @finished], do: [:_, :"$1"], else: [:"$1", :_]
      args = if mfa == @all, do: args ++ [:_, :_], else: args
      1 = :trace.function(session, mfa, [{args, [], [{:message, :"$1"}]}], [:local])
    end

    1 =
      :trace.function(
        session,
        @service,
        [
          {[:_, :_, :_, {:"$1", :_}], [{:is_pid, :"$1"}], [{:message, :"$1"}, {:exception_trace}]}
        ],
        [:local]
      )

    inventory =
      for module <- targets, into: %{} do
        functions = module.module_info(:functions)

        count =
          :trace.function(session, {module, :_, :_}, [{:_, [], [{:message, {:caller}}]}], [
            :local,
            :call_count
          ])

        true = count == length(functions) and count > 0
        {module, functions}
      end

    :trace.process(session, :all, true, @flags)

    fn ->
      :trace.process(session, :all, false, @flags)

      counts =
        for {module, functions} <- inventory, {name, arity} <- functions, into: %{} do
          mfa = {module, name, arity}
          {:traced, :local} = :trace.info(session, mfa, :traced)
          {:call_count, count} = :trace.info(session, mfa, :call_count)
          {mfa, count}
        end

      ref = :trace.delivered(session, :all)

      receive do
        {:trace_delivered, :all, ^ref} -> :ok
      after
        30_000 -> raise "trace delivery timeout"
      end

      :trace.session_destroy(session)
      send(collector, {:finish, self(), inventory})

      receive do
        {:report, ^collector, report} ->
          observed =
            for {mfa, count} <- counts, count > 0, into: %{} do
              {format_mfa(mfa), count}
            end

          if observed != report.counters,
            do: raise("resolver trace count mismatch: #{inspect({observed, report.counters})}")

          report
      after
        120_000 -> raise "trace collection timeout"
      end
    end
  end

  defp format_mfa({module, name, arity}), do: "#{inspect(module)}.#{name}/#{arity}"

  def jsonl(report) do
    rows =
      for test <- report.tests do
        mfas = for call <- test.calls, do: "#{call.module}.#{call.function}/#{call.arity}"
        %{test | calls: Enum.sort(Enum.uniq(mfas))}
      end

    (rows ++ Enum.map(report.unexecuted, &Map.put(&1, :calls, [])))
    |> Enum.sort_by(&{&1.file, &1.module, &1.name})
    |> Enum.map_join(fn row -> JSON.encode!(row) <> "\n" end)
  end

  defp collect(events, root) do
    receive do
      {:finish, pid, inventory} ->
        send(pid, {:report, self(), replay(events, inventory)})

      {:trace_ts, pid, :call, mfa, value, time} ->
        event =
          case value do
            %ExUnit.Test{} = test -> {identity(test, root), test.state}
            %ExUnit.TestModule{setup_all?: false} -> nil
            %ExUnit.TestModule{} = mod -> mod.name
            other -> other
          end

        collect([{time, pid, mfa, event} | events], root)

      {:trace_ts, pid, kind, @service, _, time} when kind in [:return_from, :exception_from] ->
        collect([{time, pid, :leave, nil} | events], root)

      {:trace_ts, pid, :spawn, child, _, time} ->
        collect([{time, pid, :spawn, child} | events], root)

      {:trace_ts, pid, :exit, _, time} ->
        collect([{time, pid, :exit, nil} | events], root)

      {:trace_ts, _, kind, _, _}
      when kind in [:register, :unregister, :link, :unlink, :getting_linked, :getting_unlinked] ->
        collect(events, root)

      {:trace_ts, _, :spawned, _, _, _} ->
        collect(events, root)

      event ->
        raise "unexpected trace event: #{inspect(elem(event, 2))}"
    end
  end

  defp identity(test, root),
    do: %{
      file: Path.relative_to(test.tags.file, root),
      module: inspect(test.module),
      name: to_string(test.name)
    }

  def replay(events, inventory) do
    initial = %{
      owners: %{},
      active: %{},
      pending: %{},
      services: %{},
      tests: %{},
      finished: %{},
      hits: %{}
    }

    sorted = Enum.sort_by(events, &elem(&1, 0))

    true =
      Enum.all?(Enum.chunk_every(sorted, 2, 1, :discard), fn [left, right] ->
        elem(left, 0) < elem(right, 0)
      end)

    state = Enum.reduce(sorted, initial, &apply_event/2)
    true = map_size(state.active) == 0
    true = map_size(state.pending) == 0

    {executed, skipped} =
      Enum.split_with(state.finished, fn {id, _} -> Map.has_key?(state.tests, id) end)

    true = length(executed) == map_size(state.tests)
    true = Enum.all?(skipped, fn {_, status} -> status in [:excluded, :skipped] end)

    # 子进程继承的是出生来源。异步消息可由另一用例发送，不能把出生来源当成请求方。
    {confirmed, ambiguous} =
      Enum.split_with(state.hits, fn
        {{nil, _}, _} -> true
        {{_, hit}, _} -> hit.kind == :direct and hit.phase in [:setup, :test]
      end)

    grouped =
      Enum.group_by(confirmed, fn {{owner, _}, _} -> owner end, fn {{_, hit}, count} ->
        Map.put(hit, :count, count)
      end)

    tests =
      for {id, status} <- executed do
        Map.merge(id, %{status: status, calls: Map.get(grouped, id, [])})
      end

    ambiguous_calls =
      for {{origin, hit}, count} <- ambiguous do
        candidate =
          case origin do
            {:module, module} -> %{module: module}
            id -> id
          end

        Map.merge(hit, %{origin: candidate, count: count})
      end

    counters =
      Enum.reduce(state.hits, %{}, fn {{_, hit}, count}, totals ->
        key = "#{hit.module}.#{hit.function}/#{hit.arity}"
        Map.update(totals, key, count, &(&1 + count))
      end)

    %{
      counters: counters,
      tests: Enum.sort(tests),
      unexecuted: Enum.sort(for {id, status} <- skipped, do: Map.put(id, :status, status)),
      module_calls: [],
      ambiguous_calls: ambiguous_calls,
      unknown: Map.get(grouped, nil, []),
      unattributed: Enum.sum_by(Map.get(grouped, nil, []), & &1.count),
      dropped: 0,
      ambiguous: Enum.sum_by(ambiguous_calls, & &1.count),
      targets: Enum.map(Map.keys(inventory), &inspect/1),
      installed:
        Enum.sort(
          for {module, functions} <- inventory,
              {name, arity} <- functions,
              do: format_mfa({module, name, arity})
        ),
      call_count: Enum.sum(Map.values(state.hits)),
      elixir: System.version(),
      otp: System.otp_release()
    }
  end

  defp apply_event({_, pid, @setup, {id, _}}, state) do
    false = Map.has_key?(state.tests, id)
    false = Map.has_key?(state.owners, pid)

    %{
      state
      | tests: Map.put(state.tests, id, true),
        active: Map.put(state.active, id, pid),
        owners: Map.put(state.owners, pid, {id, :direct, :setup})
    }
  end

  defp apply_event({_, pid, @body, {id, _}}, state) do
    ^pid = Map.fetch!(state.active, id)
    %{state | owners: Map.put(state.owners, pid, {id, :direct, :test})}
  end

  defp apply_event({_, _, @finished, {id, result}}, state) do
    false = Map.has_key?(state.finished, id)

    status =
      case result do
        nil -> :passed
        {kind, _} -> kind
      end

    %{state | finished: Map.put(state.finished, id, status)}
  end

  defp apply_event({_, _, @all, nil}, state), do: state

  defp apply_event({_, pid, @all, module}, state) do
    false = Map.has_key?(state.pending, pid)
    %{state | pending: Map.put(state.pending, pid, {:module, inspect(module)})}
  end

  defp apply_event({_, pid, :spawn, child}, state) do
    {module, pending} = Map.pop(state.pending, pid)

    inherited =
      if module do
        {module, :direct, :setup_all}
      else
        inherit(owner(state, pid), :child)
      end

    state = %{state | pending: pending}

    if inherited do
      false = Map.has_key?(state.owners, child)
      {id, _, _} = inherited
      active = if module, do: Map.put(state.active, id, child), else: state.active
      %{state | active: active, owners: Map.put(state.owners, child, inherited)}
    else
      state
    end
  end

  defp apply_event({_, pid, :exit, _}, state) do
    active =
      case state.owners[pid] do
        {id, :direct, _} -> Map.delete(state.active, id)
        _ -> state.active
      end

    %{
      state
      | active: active,
        owners: Map.delete(state.owners, pid),
        services: Map.delete(state.services, pid),
        pending: Map.delete(state.pending, pid)
    }
  end

  defp apply_event({_, pid, @service, caller}, state) do
    false = Map.has_key?(state.services, pid)
    %{state | services: Map.put(state.services, pid, inherit(owner(state, caller), :service))}
  end

  defp apply_event({_, pid, :leave, _}, state) do
    true = Map.has_key?(state.services, pid)
    %{state | services: Map.delete(state.services, pid)}
  end

  defp apply_event({_, pid, {module, function, arity}, caller}, state) do
    {id, kind, phase} = owner(state, pid) || {nil, :unknown, :unknown}

    route =
      case caller do
        {Absinthe.Resolution, :call, _} -> :graphql
        {_, _, _} -> :direct
        _ -> :unknown
      end

    hit = %{
      module: inspect(module),
      function: function,
      arity: arity,
      kind: kind,
      phase: phase,
      route: route,
      caller: inspect(caller)
    }

    %{state | hits: Map.update(state.hits, {id, hit}, 1, &(&1 + 1))}
  end

  defp inherit(nil, _), do: nil
  defp inherit({id, _, phase}, kind), do: {id, kind, phase}

  defp owner(state, pid) do
    case Map.get(state.services, pid, state.owners[pid]) do
      {id, _, _} = owner -> if Map.has_key?(state.active, id), do: owner
      nil -> nil
    end
  end
end
