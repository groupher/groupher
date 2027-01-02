# 只解析有限的脚本加载与编译期文件读取语法，不执行项目源码。
# 未知路径、别名、目录扫描及加载链漂移均保守保留；普通函数内的 File 读取仍在运行时发生。
defmodule ElixirScriptInputs do
  @moduledoc false
  @loaders [:require_file, :compile_file, :eval_file]
  @reads [:read, :read!, :read_file, :stream!, :open, :open!, :ls, :ls!]

  defp path(value, _attrs) when is_binary(value), do: value
  defp path({:@, _, [{name, _, _}]}, attrs), do: Map.get(attrs, name)

  defp path({{:., _, [{:__aliases__, _, [:Path]}, name]}, _, [value | _]}, attrs)
       when name in [:expand, :absname] do
    path(value, attrs)
  end

  defp path(_, _), do: nil

  defp safe_path?(value, attrs) do
    case path(value, attrs) do
      value when is_binary(value) ->
        not Regex.match?(~r/(?:[^\/]+_test\.exs|[*?{}\[\]])/, value)

      _ ->
        false
    end
  end

  defp load_target([value | rest], file, root) do
    base =
      case rest do
        [] -> Path.join(root, "backend/api")
        [{:__DIR__, _, _}] -> file |> Path.expand(root) |> Path.dirname()
        [base] when is_binary(base) -> Path.expand(base, Path.join(root, "backend/api"))
        _ -> nil
      end

    if (is_binary(value) and base) && safe_path?(value, %{}) do
      Path.expand(value, base)
    else
      nil
    end
  end

  defp load_target(_, _, _), do: nil

  defp script_loads(ast, file, root) do
    {_ast, result} =
      Macro.prewalk(ast, {false, []}, fn
        {{:., _, [_owner, name]}, _, args} = node, {unsafe, paths} when name in @loaders ->
          target = load_target(args, file, root)
          {node, {unsafe or is_nil(target), if(target, do: [target | paths], else: paths)}}

        {kind, _, args} = node, {unsafe, paths} when kind in [:alias, :import] ->
          {node,
           {unsafe or Regex.match?(~r/\b(?:File|Path|Code)\b/, Macro.to_string(args)), paths}}

        {name, _, args} = node, {unsafe, paths} when name in @loaders ->
          target = load_target(args, file, root)
          {node, {unsafe or is_nil(target), if(target, do: [target | paths], else: paths)}}

        node, acc ->
          {node, acc}
      end)

    result
  end

  defp check({:__block__, _, forms}, attrs, compile_task?) do
    Enum.reduce(forms, {true, attrs}, fn form, {safe, attrs} ->
      {current, attrs} = check(form, attrs, compile_task?)
      {safe and current, attrs}
    end)
  end

  defp check({:defmodule, _, [_name, [do: body]]}, attrs, compile_task?) do
    {safe, _} = check(body, %{}, compile_task?)
    {safe, attrs}
  end

  defp check({kind, _, _}, attrs, false) when kind in [:def, :defp, :defdelegate] do
    {true, attrs}
  end

  defp check({:@, _, [{name, _, [value]}]} = node, attrs, compile_task?) do
    safe = name != :external_resource or safe_path?(value, attrs)
    {nested, _} = children(node, attrs, compile_task?)
    {safe and nested, Map.put(attrs, name, path(value, attrs))}
  end

  defp check({{:., _, [_owner, name]}, _, _args}, attrs, _task?) when name in [:ls, :ls!] do
    {false, attrs}
  end

  defp check({{:., _, [{:__aliases__, _, [:File]}, name]}, _, [value | _]} = node, attrs, task?)
       when name in @reads do
    {nested, _} = children(node, attrs, task?)
    {safe_path?(value, attrs) and nested, attrs}
  end

  defp check(
         {{:., _, [{:__aliases__, _, [:Path]}, :wildcard]}, _, [value | _]} = node,
         attrs,
         task?
       ) do
    {nested, _} = children(node, attrs, task?)
    {safe_path?(value, attrs) and nested, attrs}
  end

  defp check({{:., _, [:file, name]}, _, [value | _]} = node, attrs, task?) when name in @reads do
    {nested, _} = children(node, attrs, task?)
    {safe_path?(value, attrs) and nested, attrs}
  end

  defp check(
         {{:., _, [_owner, :put_attribute]}, _, [_module, :external_resource, value]},
         attrs,
         _task?
       ) do
    {safe_path?(value, attrs), attrs}
  end

  defp check(node, attrs, task?), do: children(node, attrs, task?)

  defp children(node, attrs, task?) do
    values =
      cond do
        is_tuple(node) -> Tuple.to_list(node)
        is_list(node) -> node
        true -> []
      end

    {Enum.all?(values, fn value -> elem(check(value, attrs, task?), 0) end), attrs}
  end

  def safe?(%{"file" => file, "content" => content}, scripts, root, visited \\ MapSet.new()) do
    key = Path.expand(file, root)

    if MapSet.member?(visited, key) do
      true
    else
      with false <- String.contains?(content, "elixirc_exts"),
           {:ok, ast} <- Code.string_to_quoted(content),
           {false, paths} <- script_loads(ast, file, root) do
        task? =
          String.contains?(file, "/lib/mix/tasks/compile/") or String.ends_with?(file, "/mix.exs")

        visited = MapSet.put(visited, key)

        elem(check(ast, %{}, task?), 0) and
          Enum.all?(paths, fn path ->
            case Map.fetch(scripts, path) do
              {:ok, entry} ->
                with {:ok, %{type: :regular}} <- File.lstat(path),
                     {:ok, content} <- File.read(path),
                     true <-
                       Base.encode16(:crypto.hash(:sha256, content), case: :lower) ==
                         entry["hash"] do
                  safe?(%{"file" => entry["file"], "content" => content}, scripts, root, visited)
                else
                  _ -> false
                end

              :error ->
                false
            end
          end)
      else
        _ -> false
      end
    end
  end
end

:ok = :io.setopts(:standard_io, encoding: :unicode)

result =
  try do
    %{"root" => root, "sources" => sources, "scripts" => entries} =
      :stdio |> IO.read(:eof) |> JSON.decode!()

    scripts = Map.new(entries, fn source -> {Path.expand(source["file"], root), source} end)
    unsafe = Enum.reject(sources, &ElixirScriptInputs.safe?(&1, scripts, root))
    %{safe: unsafe == [], unsafeFiles: Enum.map(unsafe, & &1["file"])}
  rescue
    _ -> %{safe: false, unsafeFiles: [], unavailable: true}
  end

IO.puts(JSON.encode!(result))
