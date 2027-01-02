Code.require_file("module_identity.exs", __DIR__)
Code.require_file("dependency_edges.exs", __DIR__)

defmodule TestGraph.Consumers do
  @moduledoc """
  只读分析函数、行为、结构体和 GraphQL 入口。每条解释只展示一条可达路径。
  动态匹配只用于增加调查范围，不能据此排除测试或签收。
  """
  alias TestGraph.{ModuleIdentity, DependencyEdges}

  defp collect(ast, fun) do
    {_, rows} = Macro.prewalk(ast, [], fn node, acc -> {node, fun.(node, acc)} end)
    Enum.uniq(rows)
  end

  defp strings(ast) do
    collect(ast, fn
      {:<<>>, _, parts}, acc when is_list(parts) ->
        for [prev, part] <- Enum.chunk_every(parts, 2, 1, :discard),
            not is_binary(prev) and is_binary(part),
            [suffix] <- Regex.scan(~r/^[A-Za-z_][A-Za-z0-9_]*/, part),
            reduce: acc do
          rest -> [{:suffix, suffix} | rest]
        end

      s, acc when is_binary(s) ->
        Regex.scan(~r/[a-zA-Z_][a-zA-Z0-9_]*/, s) |> List.flatten() |> Enum.concat(acc)

      _, acc ->
        acc
    end)
  end

  defp match_field?({:suffix, suffix}, field) do
    byte_size(suffix) >= 8 and String.ends_with?(Macro.camelize(field), suffix)
  end

  defp match_field?(s, field) do
    camel = Macro.camelize(field)

    s == field or
      s == String.replace_prefix(camel, String.first(camel), String.downcase(String.first(camel)))
  end

  defp label({:dynamic, name, arity}), do: "*.#{name}/#{arity}"
  defp label({mod, name, arity}), do: "#{mod}.#{name}/#{arity}"

  defp roots(form, env) do
    collect(form, fn
      {:field, _, [field | opts]}, acc when is_atom(field) ->
        links =
          collect(opts, fn
            {:resolve, _, args}, items -> ModuleIdentity.calls(args, env) ++ items
            _, items -> items
          end)

        [{:field, Atom.to_string(field), links} | acc]

      _, acc ->
        acc
    end)
  end

  defp default_calls({:when, _, [head | _]}, env), do: default_calls(head, env)

  defp default_calls({_name, _, args}, env) when is_list(args) do
    Enum.flat_map(args, fn
      {:\\, _, [_pattern, value]} -> ModuleIdentity.calls(value, env)
      _ -> []
    end)
  end

  defp default_calls(_, _), do: []

  defp default_head(kind, head, env) do
    keys = ModuleIdentity.heads(head, env)

    if length(keys) > 1 do
      [{:defaults, keys, kind, default_calls(head, env)}]
    else
      []
    end
  end

  defp source({form, env}) do
    mod = env.module
    module_node = {mod, :__module__, 0}
    # 类型声明只声明函数签名，不会调用同一模块的实现。
    extra =
      case form do
        {:@, _, [{tag, _, _}]}
        when tag in [:spec, :callback, :macrocallback, :opaque, :type, :typep] ->
          []

        {kind, _, [_head]} when kind in [:def, :defp] ->
          []

        _ ->
          for {from, to, kind} <- DependencyEdges.edges(form, env), do: {:edge, from, to, kind}
      end

    nodes =
      case form do
        {kind, _, [head, _body]} when kind in [:def, :defp, :defdelegate] ->
          functions =
            for key <- ModuleIdentity.heads(head, env), reduce: [] do
              all ->
                [{:function, key, kind}, {:edge, key, module_node, :context} | all]
            end

          functions ++ default_head(kind, head, env)

        {kind, _, [head]} when kind in [:def, :defp] ->
          default_head(kind, head, env)

        {:@, _, [{:behaviour, _, [b]}]} ->
          [{:behaviour, mod, ModuleIdentity.resolve(b, env)}]

        {:@, _, [{:callback, _, [{:"::", _, [head, _]}]}]} ->
          for key <- ModuleIdentity.heads(head, env), do: {:callback, key}

        {:defstruct, _, _} ->
          [{:function, {mod, :__struct__, 0}, :def}]

        _ ->
          roots(form, env)
      end

    [{:module, mod} | nodes ++ extra]
  end

  defp parse(file) do
    ast = File.read!(file) |> Code.string_to_quoted!(file: file)
    forms = ModuleIdentity.forms(ast)

    if String.ends_with?(file, "_test.exs") do
      links =
        Enum.flat_map(forms, fn {form, env} ->
          for {_, to, _} <- DependencyEdges.edges(form, env), do: to
        end)

      [{:test, file, Enum.uniq(links), strings(ast)}]
    else
      Enum.flat_map(forms, &source/1)
    end
  end

  # 对动态接收者仅建立可能的回调边，不伪造唯一实现。
  defp graph(nodes) do
    implemented = for {:function, key, _kind} <- nodes, into: MapSet.new(), do: key

    # 只有完整元数已有实现，声明头才产生默认参数包装函数和调用实现的边。
    # 多个默认值的依赖取保守并集，低元数可能多选，不能用于排除测试。
    defaults =
      for {:defaults, keys, kind, calls} <- nodes,
          full = List.last(keys),
          MapSet.member?(implemented, full),
          key <- Enum.drop(keys, -1),
          node <-
            [{:function, key, kind}, {:edge, key, full, :default_argument}] ++
              Enum.map(calls, &{:edge, key, &1, :default_value}),
          do: node

    nodes = Enum.uniq(nodes ++ defaults)
    contracts = for {:callback, key} <- nodes, into: MapSet.new(), do: key
    behaviours = for {:behaviour, mod, b} <- nodes, do: {mod, b}
    grouped = Enum.group_by(behaviours, &elem(&1, 0), &elem(&1, 1))

    callbacks =
      for {:function, {mod, n, a} = key, kind} <- nodes,
          kind != :defp,
          b <- Map.get(grouped, mod, []),
          MapSet.member?(contracts, {b, n, a}),
          do: {{:dynamic, n, a}, key, :callback}

    edges = for {:edge, from, to, kind} <- nodes, do: {from, to, kind}

    index =
      Enum.group_by(Enum.uniq(callbacks ++ edges), &elem(&1, 1), fn {from, _, kind} ->
        {from, kind}
      end)

    {nodes, index, callbacks}
  end

  defp visit(queue, paths, index) do
    case :queue.out(queue) do
      {:empty, _} ->
        paths

      {{:value, {mod, n, a} = key}, tail} ->
        links =
          Map.get(index, key, []) ++
            if(a == :unknown, do: [], else: Map.get(index, {mod, n, :unknown}, []))

        {next, updated} =
          Enum.reduce(links, {tail, paths}, fn {from, _kind}, {q, acc} ->
            if Map.has_key?(acc, from) do
              {q, acc}
            else
              {:queue.in(from, q), Map.put(acc, from, [label(from) | Map.fetch!(paths, key)])}
            end
          end)

        visit(next, updated, index)
    end
  end

  defp explain(nodes, index, callbacks, target) do
    {owner, signature} =
      case Regex.run(~r/^(.+)\.([a-zA-Z_][a-zA-Z0-9_!?]*)\/(\d+)$/, target) do
        [_, module, name, arity] ->
          {module, "#{module}.#{name}/#{String.to_integer(arity)}"}

        nil ->
          {target, nil}
      end

    unless {:module, owner} in nodes, do: raise("target absent: #{owner}")

    initial =
      for {:function, {^owner, _, _} = key, kind} <- nodes,
          (signature && label(key) == signature) || (!signature && kind != :defp),
          do: key

    keys =
      Enum.sort(Enum.uniq(if(signature, do: initial, else: [{owner, :__struct__, 0} | initial])))

    paths = visit(:queue.from_list(keys), Map.new(keys, &{&1, [label(&1)]}), index)

    lookup =
      Enum.reduce(paths, paths, fn {{mod, n, _}, path}, acc ->
        Map.put_new(acc, {mod, n, :unknown}, path)
      end)

    fields =
      for {:field, field, calls} <- nodes,
          call <- calls,
          path = lookup[call],
          into: %{},
          do: {field, path}

    hits =
      for {:test, file, calls, strings} <- nodes, into: %{} do
        direct = for call <- calls, path = lookup[call], do: path

        gql =
          for {field, path} <- fields,
              Enum.any?(strings, &match_field?(&1, field)),
              do: [field | path]

        {file, Enum.sort(Enum.uniq(direct ++ gql))}
      end

    counts = for {:edge, from, to, kind} <- nodes, paths[from] && lookup[to], do: kind

    %{
      target: target,
      roots: Enum.map(keys, &label/1),
      rootStatus: if(signature && initial == [], do: "signature-absent", else: "present"),
      feedbackOnly: true,
      requiresFull: true,
      verified: false,
      limitations: ["unresolved-macros-and-runtime-dispatch", "no-negative-proof"],
      callbacks: Enum.sort(Enum.uniq(for {_, key, _} <- callbacks, paths[key], do: label(key))),
      fields: fields,
      edgeKinds: Enum.frequencies(counts),
      testFiles: map_size(hits),
      consumers: Map.reject(hits, fn {_, v} -> v == [] end)
    }
  end

  def analyze_many(files, targets) do
    started = System.monotonic_time()
    nodes = Enum.flat_map(Enum.sort(files), &parse/1)
    {nodes, index, callbacks} = graph(nodes)

    results =
      Map.new(targets, fn target -> {target, explain(nodes, index, callbacks, target)} end)

    %{
      analysisUs:
        System.convert_time_unit(System.monotonic_time() - started, :native, :microsecond),
      results: results
    }
  end

  def analyze(files, target) do
    report = analyze_many(files, [target])
    Map.put(report.results[target], :analysisUs, report.analysisUs)
  end
end

if System.argv() != [] do
  files =
    Enum.flat_map(
      ["lib/**/*.ex", "test/**/*.ex", "test/**/*_test.exs", "dev/seed/**/*_test.exs"],
      &Path.wildcard/1
    )

  report =
    case System.argv() do
      [target] -> TestGraph.Consumers.analyze(files, target)
      targets -> TestGraph.Consumers.analyze_many(files, targets)
    end

  IO.puts(JSON.encode!(report))
end
