defmodule TestGraph.ModuleIdentity do
  @moduledoc "离线词法模块与 MFA 线索；不展开宏，缺边不能用于排除。"

  def resolve({:__MODULE__, _, _}, env), do: env.module

  def resolve({:__aliases__, _, parts}, env) do
    case parts do
      [Elixir | rest] -> join_parts(rest, %{env | aliases: %{}})
      _ -> join_parts(parts, env)
    end
  end

  def resolve(atom, _) when is_atom(atom) and atom not in [nil, true, false] do
    atom |> Atom.to_string() |> String.replace_prefix("Elixir.", "")
  end

  def resolve(_, _), do: nil

  defp join_parts([{:__MODULE__, _, _} | tail], env) do
    if env.module && Enum.all?(tail, &is_atom/1), do: Enum.join([env.module | tail], ".")
  end

  defp join_parts(parts, env) do
    if parts != [] && Enum.all?(parts, &is_atom/1) do
      [first | rest] = Enum.map(parts, &Atom.to_string/1)

      case Map.fetch(env.aliases, first) do
        {:ok, nil} -> nil
        {:ok, full} -> Enum.join([full | rest], ".")
        :error -> Enum.join([first | rest], ".")
      end
    end
  end

  def forms(ast), do: module_forms(ast, %{module: nil, aliases: %{}, imports: []})
  defp list({:__block__, _, forms}), do: forms
  defp list(nil), do: []
  defp list(ast), do: [ast]

  defp module_forms(ast, env) do
    {rows, _} =
      Enum.reduce(list(ast), {[], env}, fn
        {:defmodule, _, [name, opts]}, {rows, current} ->
          module = module_name(name, current)
          nested = %{current | module: module}
          next = if current.module && module, do: bind_alias(current, module, nil), else: current
          {rows ++ module_forms(opts[:do], nested), next}

        form, {rows, current} ->
          next = lexical(form, current)
          own = if current.module, do: [{form, current}], else: []
          {rows ++ own, next}
      end)

    rows
  end

  defp module_name({:__aliases__, _, [Elixir | _]} = ast, env), do: resolve(ast, env)

  defp module_name({:__aliases__, _, [first | _]} = ast, env) when is_atom(first) do
    full = resolve(ast, env)

    if env.module && !Map.has_key?(env.aliases, Atom.to_string(first)) do
      env.module <> "." <> full
    else
      full
    end
  end

  defp module_name(ast, env), do: resolve(ast, env)

  defp lexical({:alias, _, args}, env) do
    {target, opts} =
      case args do
        [target] -> {target, []}
        [target, opts] -> {target, opts}
      end

    case target do
      {{:., _, [base, :{}]}, _, members} ->
        Enum.reduce(members, env, fn member, acc ->
          full = resolve(base, env)
          suffix = resolve(member, %{env | aliases: %{}})
          bind_alias(acc, if(full && suffix, do: full <> "." <> suffix), nil)
        end)

      _ ->
        bind_alias(env, resolve(target, env), opts[:as])
    end
  end

  defp lexical({:import, _, [module | _]}, env) do
    %{env | imports: Enum.uniq([resolve(module, env) | env.imports])}
  end

  defp lexical(_, env), do: env

  defp bind_alias(env, full, as) do
    short =
      if as,
        do: resolve(as, %{env | aliases: %{}}),
        else: full && List.last(String.split(full, "."))

    if short, do: %{env | aliases: Map.put(env.aliases, short, full)}, else: env
  end

  def heads({:when, _, [head | _]}, env), do: heads(head, env)

  def heads({name, _, args}, env) when is_atom(name) and (is_list(args) or is_nil(args)) do
    args = args || []
    defaults = Enum.count(args, &match?({:\\, _, _}, &1))
    for arity <- (length(args) - defaults)..length(args), do: {env.module, name, arity}
  end

  def heads(_, _), do: []

  def calls(ast, env) do
    walk(ast, Map.put_new(env, :imports, [])) |> Enum.uniq() |> Enum.sort()
  end

  defp walk({:__block__, _, forms}, env) do
    {calls, _} =
      Enum.reduce(forms, {[], env}, fn form, {acc, current} ->
        {acc ++ walk(form, current), lexical(form, current)}
      end)

    calls
  end

  defp walk({:|>, _, [left, right]}, env), do: walk(left, env) ++ invoke(right, env, 1)

  defp walk({:&, _, [{:/, _, [target, arity]}]}, env) when is_integer(arity) do
    case target do
      {{:., _, [receiver, name]}, _, _} when is_atom(name) ->
        [{resolve(receiver, env) || :dynamic, name, arity}]

      {name, _, _} when is_atom(name) ->
        local(name, arity, env)

      _ ->
        [{:dynamic, :__call__, arity}]
    end
  end

  defp walk({:alias, _, _}, _), do: []
  defp walk({:import, _, _}, _), do: []

  defp walk({kind, _, [head, opts]}, env) when kind in [:def, :defp, :defmacro, :defmacrop] do
    head_calls(head, env) ++ walk(opts, env)
  end

  defp walk({:defmodule, _, _}, _), do: []
  defp walk({{:., _, _}, _, _} = node, env), do: invoke(node, env, 0)

  defp walk({name, _, args} = node, env) when is_atom(name) and is_list(args) do
    if Macro.special_form?(name, length(args)) or
         name in [:defdelegate, :__aliases__, :@, :when, :\\] do
      Enum.flat_map(args, &walk(&1, env))
    else
      invoke(node, env, 0)
    end
  end

  defp walk(tuple, env) when is_tuple(tuple),
    do: tuple |> Tuple.to_list() |> Enum.flat_map(&walk(&1, env))

  defp walk(list, env) when is_list(list), do: Enum.flat_map(list, &walk(&1, env))
  defp walk(_, _), do: []

  defp invoke({{:., _, [receiver, name]}, _, args}, env, extra)
       when is_atom(name) and is_list(args) do
    [
      {resolve(receiver, env) || :dynamic, name, length(args) + extra}
      | walk(receiver, env) ++ Enum.flat_map(args, &walk(&1, env))
    ]
  end

  defp invoke({name, _, args}, env, extra) when is_atom(name) and is_list(args) do
    local(name, length(args) + extra, env) ++ Enum.flat_map(args, &walk(&1, env))
  end

  defp invoke({{:., _, [_]}, _, args}, env, extra) when is_list(args) do
    [{:dynamic, :__call__, length(args) + extra} | Enum.flat_map(args, &walk(&1, env))]
  end

  defp invoke(_, _, _), do: [{:dynamic, :__call__, :unknown}]

  defp head_calls({:when, _, [head | guards]}, env) do
    head_calls(head, env) ++ Enum.flat_map(guards, &walk(&1, env))
  end

  defp head_calls({_, _, args}, env) when is_list(args) do
    Enum.flat_map(args, fn
      {:\\, _, [_, default]} -> walk(default, env)
      _ -> []
    end)
  end

  defp head_calls(_, _), do: []
  defp local(:apply, _, _), do: [{:dynamic, :apply, :unknown}]

  defp local(name, arity, env) do
    base = [{env.module || :dynamic, name, arity}]
    if env.imports == [], do: base, else: [{:dynamic, name, arity} | base]
  end
end
