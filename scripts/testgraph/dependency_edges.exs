# 正向依赖线索：结构体和委托不等同于实际执行或排除证明。
defmodule TestGraph.DependencyEdges do
  @moduledoc "离线提取完整模块身份下的结构体、委托及调用边。"
  alias TestGraph.ModuleIdentity

  def edges(form, env) do
    sources = sources(form, env)
    targets = targets(form, env)

    for source <- sources, {target, kind} <- targets do
      {source, target, kind}
    end
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp sources({kind, _, [head | _]}, env) when kind in [:def, :defp, :defdelegate] do
    ModuleIdentity.heads(head, env)
  end

  defp sources(_, env), do: [{env.module, :__module__, 0}]

  defp targets({:defdelegate, _, [head, options]} = form, env) when is_list(options) do
    owner = ModuleIdentity.resolve(Keyword.get(options, :to), env) || :dynamic

    delegates =
      for {_module, name, arity} <- ModuleIdentity.heads(head, env) do
        {{owner, Keyword.get(options, :as, name), arity}, :delegate}
      end

    delegates ++ structs(form, env)
  end

  defp targets({kind, _, [head, clauses]} = form, env) when kind in [:def, :defp] do
    calls = ModuleIdentity.calls(clauses, env) ++ head_calls(head, env)
    Enum.map(calls, &{&1, :call}) ++ structs(form, env)
  end

  defp targets(form, env) do
    Enum.map(ModuleIdentity.calls(form, env), &{&1, :call}) ++ structs(form, env)
  end

  defp head_calls({:when, _, [head | guards]}, env) do
    head_calls(head, env) ++ ModuleIdentity.calls(guards, env)
  end

  defp head_calls({_name, _, args}, env) when is_list(args) do
    Enum.flat_map(args, fn
      {:\\, _, [_pattern, default]} -> ModuleIdentity.calls(default, env)
      _ -> []
    end)
  end

  defp head_calls(_, _), do: []

  defp structs(form, env) do
    {_, rows} =
      Macro.prewalk(form, [], fn
        {:%, _, [owner, _]} = node, acc ->
          {node, [struct_target(owner, env) | acc]}

        {name, _, [owner | _]} = node, acc when name in [:struct, :struct!] ->
          {node, [struct_target(owner, env) | acc]}

        {{:., _, [receiver, name]}, _, [owner | _]} = node, acc
        when name in [:struct, :struct!] ->
          if ModuleIdentity.resolve(receiver, env) == "Kernel" do
            {node, [struct_target(owner, env) | acc]}
          else
            {node, acc}
          end

        node, acc ->
          {node, acc}
      end)

    Enum.uniq(rows)
  end

  defp struct_target(owner, env) do
    {{ModuleIdentity.resolve(owner, env) || :dynamic, :__struct__, 0}, :struct}
  end
end
