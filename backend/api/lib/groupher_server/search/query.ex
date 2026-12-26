defmodule GroupherServer.Search.Query do
  @moduledoc """
  版本化保存形状。只保存声明式条件，执行时重新绑定身份、能力和时间。

      JSON -> 有界规范化定义 -> 领域字段表与 Q1 校验
  """

  @max_bytes 32_768
  @max_sources 8
  @max_communities 64
  @max_sort 4
  @limits %{max_depth: 8, max_leaves: 32, max_in_values: 32, max_text_bytes: 256}
  @keys ~w(version text communities sources sort)
  @ops ~w(eq in gt gte lt lte contains prefix within)
  @enforce_keys [:text, :communities, :sources, :sort]
  defstruct @enforce_keys
  @type t :: %__MODULE__{}

  @doc "每个来源的表达式预算。"
  def limits, do: @limits

  @doc "解析版本 1，限制原始输入，保留分组顺序和动态变量。"
  def decode(json) when is_binary(json) and byte_size(json) > @max_bytes do
    {:error, :budget_exceeded}
  end

  def decode(json) when is_binary(json) do
    case Jason.decode(json, objects: :ordered_objects) do
      {:ok, object} ->
        with {:ok, map} <- unpack(object) do
          decode(map)
        end

      _ ->
        {:error, :invalid_query}
    end
  end

  def decode(%__MODULE__{} = query), do: decode(definition(query))

  def decode(%{"version" => 1, "sources" => sources} = map) do
    with true <- Map.keys(map) -- @keys == [],
         {:ok, text} <- text(Map.get(map, "text", "")),
         {:ok, communities} <- communities(Map.get(map, "communities", :omitted)),
         {:ok, sources} <- sources(sources),
         {:ok, sort} <- sort(Map.get(map, "sort", [])) do
      {:ok, %__MODULE__{text: text, communities: communities, sources: sources, sort: sort}}
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_query}
    end
  end

  def decode(%{"version" => version}) when version != 1, do: {:error, :unsupported_version}
  def decode(_), do: {:error, :invalid_query}

  @doc "编码规范化定义，固定对象键顺序。"
  def encode(query) do
    with {:ok, query} <- decode(query),
         {:ok, json} <- query |> definition() |> ordered() |> Jason.encode() do
      if byte_size(json) <= @max_bytes, do: {:ok, json}, else: {:error, :budget_exceeded}
    end
  end

  defp definition(query) do
    map = %{
      "version" => 1,
      "text" => query.text,
      "sources" => query.sources,
      "sort" => query.sort
    }

    if is_nil(query.communities), do: map, else: Map.put(map, "communities", query.communities)
  end

  defp ordered(map) when is_map(map) do
    map |> Enum.sort() |> Enum.map(fn {k, v} -> {k, ordered(v)} end) |> Jason.OrderedObject.new()
  end

  defp ordered(list) when is_list(list), do: Enum.map(list, &ordered/1)
  defp ordered(value), do: value

  defp unpack(%Jason.OrderedObject{values: values}) do
    if length(values) == map_size(Map.new(values)) do
      with {:ok, pairs} <-
             collect(values, fn {key, value} ->
               with {:ok, value} <- unpack(value), do: {:ok, {key, value}}
             end) do
        {:ok, Map.new(pairs)}
      end
    else
      {:error, :invalid_query}
    end
  end

  defp unpack(list) when is_list(list), do: collect(list, &unpack/1)
  defp unpack(value), do: {:ok, value}

  defp text(value) when is_binary(value) and byte_size(value) > @limits.max_text_bytes do
    {:error, :budget_exceeded}
  end

  defp text(value) when is_binary(value) do
    if valid_string?(value), do: {:ok, String.trim(value)}, else: {:error, :invalid_query}
  end

  defp text(_), do: {:error, :invalid_query}

  defp communities(:omitted), do: {:ok, nil}

  defp communities(list) when is_list(list) and length(list) > @max_communities do
    {:error, :budget_exceeded}
  end

  defp communities(list) when is_list(list) do
    if Enum.all?(list, &identifier?/1) do
      {:ok, Enum.sort(Enum.uniq(list))}
    else
      {:error, :invalid_query}
    end
  end

  defp communities(_), do: {:error, :invalid_query}

  defp sources(list) when is_list(list) and length(list) > @max_sources do
    {:error, :budget_exceeded}
  end

  defp sources([_ | _] = list) do
    with {:ok, sources} <- collect(list, &source/1),
         true <- unique?(sources, "resource") do
      {:ok, sources}
    else
      false -> {:error, :invalid_query}
      error -> error
    end
  end

  defp sources(_), do: {:error, :invalid_query}

  defp source(%{"resource" => name} = source) when map_size(source) == 1 do
    if identifier?(name), do: {:ok, source}, else: {:error, :invalid_query}
  end

  defp source(%{"resource" => name, "filter" => filter} = source) when map_size(source) == 2 do
    with true <- identifier?(name),
         {:ok, tree, _} <- filter(filter, 1, 0) do
      {:ok, Map.put(source, "filter", tree)}
    else
      false -> {:error, :invalid_query}
      error -> error
    end
  end

  defp source(_), do: {:error, :invalid_query}

  defp filter(_, depth, _) when depth > @limits.max_depth, do: {:error, :budget_exceeded}
  defp filter(_, _, count) when count >= @limits.max_leaves, do: {:error, :budget_exceeded}

  defp filter(tree, depth, count) when is_map(tree) and map_size(tree) == 1 do
    case Map.to_list(tree) do
      [{"not", node}] ->
        with {:ok, child, count} <- filter(node, depth + 1, count) do
          {:ok, %{"not" => child}, count}
        end

      [{op, [_ | _] = nodes}] when op in ["and", "or"] ->
        with {:ok, children, count} <- children(nodes, depth + 1, count, []) do
          {:ok, %{op => children}, count}
        end

      _ ->
        {:error, :invalid_filter}
    end
  end

  defp filter(%{"field" => field, "op" => "is_null"} = tree, _, count) when map_size(tree) == 2 do
    if identifier?(field), do: {:ok, tree, count + 1}, else: {:error, :invalid_filter}
  end

  defp filter(%{"field" => field, "op" => op, "value" => value} = tree, _, count)
       when map_size(tree) == 3 and op in @ops do
    with true <- identifier?(field),
         {:ok, value} <- value(op, value) do
      {:ok, Map.put(tree, "value", value), count + 1}
    else
      false -> {:error, :invalid_filter}
      error -> error
    end
  end

  defp filter(_, _, _), do: {:error, :invalid_filter}

  defp children([], _, count, acc), do: {:ok, Enum.reverse(acc), count}

  defp children([node | rest], depth, count, acc) do
    with {:ok, child, count} <- filter(node, depth, count) do
      children(rest, depth, count, [child | acc])
    end
  end

  defp children(_, _, _, _), do: {:error, :invalid_filter}

  defp value("in", list) when is_list(list) and length(list) > @limits.max_in_values do
    {:error, :budget_exceeded}
  end

  defp value("in", [_ | _] = list) do
    with {:ok, values} <- collect(list, &scalar/1) do
      {:ok, Enum.sort(Enum.uniq(values))}
    end
  end

  defp value("in", _), do: {:error, :invalid_filter}

  defp value(op, value) when op in ["contains", "prefix"] do
    with {:ok, trimmed} <- text(value), true <- trimmed != "" do
      {:ok, value}
    else
      {:error, :budget_exceeded} = error -> error
      _ -> {:error, :invalid_filter}
    end
  end

  defp value(_, value), do: scalar(value)

  defp scalar(%{"var" => "me"} = value) when map_size(value) == 1, do: {:ok, value}

  defp scalar(value)
       when is_integer(value) and
              value not in -9_223_372_036_854_775_808..9_223_372_036_854_775_807 do
    {:error, :invalid_filter}
  end

  defp scalar(value) when is_boolean(value) or is_number(value), do: {:ok, value}

  defp scalar(value) when is_binary(value) and byte_size(value) > @limits.max_text_bytes do
    {:error, :budget_exceeded}
  end

  defp scalar(value) do
    if identifier?(value), do: {:ok, value}, else: {:error, :invalid_filter}
  end

  defp sort(list) when is_list(list) and length(list) > @max_sort, do: {:error, :budget_exceeded}

  defp sort(list) when is_list(list) do
    valid =
      Enum.all?(list, fn
        %{"field" => field, "direction" => direction} = item when map_size(item) == 2 ->
          identifier?(field) and direction in ["asc", "desc"]

        _ ->
          false
      end)

    if valid and unique?(list, "field"), do: {:ok, list}, else: {:error, :unsupported_sort}
  end

  defp sort(_), do: {:error, :unsupported_sort}

  defp unique?(list, key), do: length(Enum.uniq_by(list, &Map.fetch!(&1, key))) == length(list)

  defp identifier?(value) do
    is_binary(value) and byte_size(value) <= @limits.max_text_bytes and valid_string?(value) and
      String.trim(value) != ""
  end

  defp valid_string?(value), do: String.valid?(value) and not String.contains?(value, <<0>>)

  defp collect(list, fun) do
    Enum.reduce_while(list, {:ok, []}, fn item, {:ok, acc} ->
      case fun.(item) do
        {:ok, value} -> {:cont, {:ok, [value | acc]}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, acc} -> {:ok, Enum.reverse(acc)}
      error -> error
    end
  end
end
