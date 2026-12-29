defmodule ResolverBoundaryReport do
  @moduledoc false

  @grant_constants "../packages/contracts/permissions/actions.contract.json"
                   |> Path.expand(__DIR__)
                   |> File.read!()
                   |> JSON.decode!()
                   |> Map.fetch!("permissions")
                   |> Enum.map(fn %{"action" => action} -> action |> String.replace(".", "_") |> String.to_atom() end)

  @persistence ["GroupherServer.Repo", "Helper.ORM", "Ecto.Query"]
  @query_imports ~w(from where or_where join select select_merge order_by group_by having limit offset distinct preload lock union union_all subquery dynamic exclude windows)a
  @types [:spec, :type, :typep, :opaque, :callback, :macrocallback]
  @models ~w(User Community Category Article Comment CommunityTag CommunityTagGroup)

  def scan!(file, contexts) do
    ast = Code.string_to_quoted!(File.read!(file), columns: true, file: file)
    ast |> walk(%{aliases: %{}, imports: []}, contexts, []) |> Enum.reverse()
  end

  defp walk({:__block__, _, nodes}, env, contexts, acc) do
    {_, acc} =
      Enum.reduce(nodes, {env, acc}, fn node, {scope, findings} ->
        {bind(node, scope), walk(node, scope, contexts, findings)}
      end)

    acc
  end

  defp walk({:@, _, [{type, _, _}]}, _, _, acc) when type in @types, do: acc
  defp walk({:alias, _, _}, _, _, acc), do: acc

  defp walk({:import, meta, [mod | _]}, env, contexts, acc) do
    record(acc, contexts, meta, module(mod, env), nil, nil, "import")
  end

  defp walk({type, _, [_head | body]}, env, contexts, acc)
       when type in [:def, :defp, :defmacro, :defmacrop, :->] do
    walk(body, env, contexts, acc)
  end

  defp walk({op, _, [_pattern, value]}, env, contexts, acc) when op in [:=, :<-],
    do: walk(value, env, contexts, acc)

  defp walk({:|>, _, [left, {{:., _, [mod, name]}, meta, args}]}, env, contexts, acc) do
    acc = record(acc, contexts, meta, module(mod, env), name, length(args) + 1, "pipeline")
    walk([left | args], env, contexts, acc)
  end

  defp walk({:&, meta, [{:/, _, [{{:., _, [mod, name]}, _, _}, arity]}]}, env, contexts, acc) do
    record(acc, contexts, meta, module(mod, env), name, arity, "capture")
  end

  defp walk({:apply, meta, [mod, name, args]}, env, contexts, acc) when is_atom(name) do
    acc = record(acc, contexts, meta, module(mod, env), name, arity(args), "apply")
    walk(args, env, contexts, acc)
  end

  defp walk({:batch, meta, [{mod, name} | args]}, env, contexts, acc) when is_atom(name) do
    acc = record(acc, contexts, meta, module(mod, env), name, 2, "callback")
    walk(args, env, contexts, acc)
  end

  defp walk({:batch, meta, [_ | args]}, env, contexts, acc) do
    acc = manual(acc, meta, "callback_target", nil, nil, nil, "callback")
    walk(args, env, contexts, acc)
  end

  defp walk(
         {:resolve, meta, [{:&, _, [{:/, _, [{{:., _, [mod, name]}, _, _}, arity]}]}]},
         env,
         contexts,
         acc
       ) do
    record(acc, contexts, meta, module(mod, env), name, arity, "callback")
  end

  defp walk({{:., _, [mod, name]}, meta, args}, env, contexts, acc) do
    target = module(mod, env)

    acc =
      case {target, name, args} do
        {m, :apply, [receiver, fun, params]} when m in ["Kernel", ":erlang"] and is_atom(fun) ->
          record(acc, contexts, meta, module(receiver, env), fun, arity(params), "apply")

        {"Map", :from_struct, [value]} ->
          case value do
            {:%, _, [shape, _]} ->
              if model?(module(shape, env)),
                do: finding(acc, meta, ["persistence_shape"], target, name, 1, "projection"),
                else: acc

            _ ->
              manual(acc, meta, "persistence_shape", target, name, 1, "projection")
          end

        _ ->
          record(acc, contexts, meta, target, name, length(args), "call")
      end

    walk(args, env, contexts, acc)
  end

  defp walk({:%, meta, [mod, {:%{}, _, [_ | _] = fields}]}, env, contexts, acc) do
    target = module(mod, env)

    acc =
      if model?(target),
        do: finding(acc, meta, ["persistence_shape"], target, nil, nil, "struct"),
        else: acc

    walk(fields, env, contexts, acc)
  end

  defp walk({name, meta, args}, env, contexts, acc) when is_atom(name) and is_list(args) do
    acc =
      Enum.reduce(env.imports, acc, fn {mod, opts}, result ->
        if imported?(mod, opts, name, length(args)),
          do: record(result, contexts, meta, mod, name, length(args), "imported_call"),
          else: result
      end)

    walk(args, env, contexts, acc)
  end

  defp walk(nodes, env, contexts, acc) when is_list(nodes),
    do: Enum.reduce(nodes, acc, &walk(&1, env, contexts, &2))

  defp walk({_key, value}, env, contexts, acc), do: walk(value, env, contexts, acc)
  defp walk(_, _, _, acc), do: acc

  defp bind({:alias, _, [{{:., _, [base, :{}]}, _, names}]}, env) do
    Enum.reduce(names, env, fn {:__aliases__, _, parts}, scope ->
      put_alias(scope, List.last(parts), Enum.join([module(base, env) | parts], "."))
    end)
  end

  defp bind({:alias, _, [mod | options]}, env) do
    with {:__aliases__, _, parts} <- mod do
      key =
        case options do
          [[as: {:__aliases__, _, [alias_name]}]] -> alias_name
          _ -> List.last(parts)
        end

      put_alias(env, key, module(mod, env))
    else
      _ -> env
    end
  end

  defp bind({:import, _, [mod | options]}, env) do
    case module(mod, env) do
      target when target in @persistence ->
        %{env | imports: [{target, List.first(options, [])} | env.imports]}

      _ ->
        env
    end
  end

  defp bind(_, env), do: env
  defp put_alias(env, key, target), do: %{env | aliases: Map.put(env.aliases, key, target)}

  defp module({:__aliases__, _, [:"Elixir" | parts]}, _), do: Enum.join(parts, ".")

  defp module({:__aliases__, _, [first | rest]}, env),
    do: Enum.join([Map.get(env.aliases, first, first) | rest], ".")

  defp module(value, _) when is_atom(value), do: inspect(value)
  defp module(_, _), do: nil

  defp imported?(mod, opts, name, arity) do
    case Keyword.get(opts, :only) do
      values when is_list(values) ->
        {name, arity} in values

      _ ->
        mod == "Ecto.Query" and name in @query_imports and
          {name, arity} not in Keyword.get(opts, :except, [])
    end
  end

  defp arity(args) when is_list(args), do: length(args)
  defp arity(_), do: nil

  defp model?(name) when is_binary(name),
    do: String.contains?(name, ".Model.") and List.last(String.split(name, ".")) in @models

  defp model?(_), do: false

  defp record(acc, _, meta, "Helper.OgInfo", :get, arity, form),
    do: manual(acc, meta, "link_metadata_owner", "Helper.OgInfo", :get, arity, form)

  defp record(acc, _, _, "GroupherServer.Passport.GateAction", name, 0, "call")
       when name in @grant_constants, do: acc

  defp record(acc, contexts, meta, target, name, arity, form) do
    rules =
      []
      |> add(target in @persistence, "persistence_access")
      |> add(
        name != :error_pattern and is_binary(target) and
          Enum.any?(contexts, &String.starts_with?(target, &1 <> ".")),
        "context_internal_call"
      )

    cond do
      form == "callback" and is_nil(target) ->
        manual(acc, meta, "callback_target", target, name, arity, form)

      rules == [] ->
        acc

      form == "callback" ->
        finding(acc, meta, ["callback_target" | rules], target, name, arity, form)

      true ->
        finding(acc, meta, rules, target, name, arity, form)
    end
  end

  defp add(rules, true, rule), do: rules ++ [rule]
  defp add(rules, false, _), do: rules

  defp manual(acc, meta, rule, target, name, arity, form),
    do: [entry(meta, [rule], target, name, arity, form, "manual_review") | acc]

  defp finding(acc, meta, rules, target, name, arity, form),
    do: [entry(meta, rules, target, name, arity, form, "finding") | acc]

  defp entry(meta, [rule | related], target, name, arity, form, level) do
    %{
      rule: rule,
      relatedRules: related,
      line: meta[:line] || 1,
      column: meta[:column] || 1,
      module: target,
      function: name && Atom.to_string(name),
      arity: arity,
      form: form,
      level: level
    }
  end
end

[registry | files] = System.argv()

contexts =
  registry
  |> File.read!()
  |> JSON.decode!()
  |> Map.fetch!("contexts")
  |> Map.keys()
  |> Enum.map(fn name ->
    file = Path.join([Path.dirname(registry), "lib", "groupher_server", name <> ".ex"])
    {:defmodule, _, [target, _]} = Code.string_to_quoted!(File.read!(file), file: file)
    Macro.to_string(target)
  end)

IO.puts(
  JSON.encode!(
    Enum.flat_map(files, fn file ->
      Enum.map(ResolverBoundaryReport.scan!(file, contexts), &Map.put(&1, :path, file))
    end)
  )
)
