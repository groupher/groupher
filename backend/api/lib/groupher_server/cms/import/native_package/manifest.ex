defmodule GroupherServer.CMS.Import.NativePackage.Manifest do
  @moduledoc """
  校验 v2 闭合清单和导航预算，保留数组顺序。

      文件清单 -> 路径与导航约束 -> 有序集合和正文索引
  """

  alias GroupherServer.CMS
  alias CMS.Import.NativePackage.JSON

  @node [{"nodeKey", :source_key}, {"title", :title}]
  @fields %{
    root: [
      {"version", {:const, 2}},
      {"sourceKey", :id},
      {"scope", {:enum, ["public", "draft"]}},
      {"contents", {:array, :content}},
      {"assets", {:array, :asset}},
      {"collections", {:array, :collection}}
    ],
    content: [
      {"contentKey", :source_key},
      {"codec", {:const, "plate-v1"}},
      {"path", :path},
      {"digest", :string}
    ],
    asset: [{"assetKey", :source_key}, {"path", :path}, {"digest", :string}],
    collection: [
      {"sourceCollectionKey", :source_key},
      {"title", :title},
      {"slug", :id},
      {"tabs", {:array, :tab}},
      {"pins", {:array, :pin}}
    ],
    pin: [{"nodeKey", :source_key}],
    tab: @node ++ [{"groups", {:array, :group}}],
    group: @node ++ [{"pages", {:array, :entry}}],
    nested: @node ++ [{"type", {:const, "group"}}, {"pages", {:array, :entry}}],
    page: @node ++ [{"type", {:const, "page"}}, {"contentKey", :source_key}],
    link: @node ++ [{"type", {:const, "link"}}, {"target", :target}],
    target: [
      {"sourceCollectionKey", :source_key},
      {"nodeKey", :source_key},
      {"contentKey", :source_key}
    ]
  }
  @nav [:tab, :group, :nested, :page, :link, :pin]

  def validate(value) do
    with {:ok, _} <- check(value, :root, "", 0, 0), do: {:ok, value}
  end

  def valid_path?(path) when is_binary(path) do
    String.valid?(path) and not Regex.match?(~r/^[A-Za-z]:|[\\\x00-\x1f\x7f]/, path) and
      Enum.all?(String.split(path, "/"), &(&1 not in ["", ".", ".."]))
  end

  def valid_path?(_), do: false

  defp check([], {:array, :collection}, path, _, _), do: schema(path, "空集合列表")

  defp check(values, {:array, type}, path, depth, count) when is_list(values) do
    values
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, count}, fn {value, i}, {:ok, total} ->
      case check(value, type, "#{path}.#{i}", depth, total) do
        {:ok, _} = result -> {:cont, result}
        error -> {:halt, error}
      end
    end)
  end

  defp check(%{"type" => "page"} = node, :entry, path, depth, count) do
    check(node, :page, path, depth, count)
  end

  defp check(%{"type" => "link"} = node, :entry, path, depth, count) do
    check(node, :link, path, depth, count)
  end

  defp check(%{"type" => "group"} = node, :entry, path, depth, count) do
    check(node, :nested, path, depth, count)
  end

  defp check(_, :entry, path, _, _), do: schema("#{path}.type", "节点类型")

  defp check(value, type, path, depth, count) when is_map(value) and is_map_key(@fields, type) do
    fields = Map.fetch!(@fields, type)
    keys = Enum.map(fields, &elem(&1, 0))
    optional = optional_fields(type)
    depth = if type in @nav, do: depth + 1, else: depth
    count = if type in @nav, do: count + 1, else: count

    cond do
      depth > 32 ->
        limit(path, "导航深度超限")

      count > 6_000 ->
        limit(path, "导航节点超限")

      true ->
        with {:ok, :pass} <- closed(value, keys ++ optional, path),
             {:ok, :pass} <- optional_values(value, type, optional, path) do
          Enum.reduce_while(fields, {:ok, count}, fn {key, kind}, {:ok, total} ->
            field = join(path, key)

            case check(Map.get(value, key), kind, field, depth, total) do
              {:ok, _} = result -> {:cont, result}
              error -> {:halt, error}
            end
          end)
        end
    end
  end

  defp check(value, {:const, expected}, _, _, count) when value === expected, do: {:ok, count}

  defp check(value, {:enum, values}, path, _, count) do
    if value in values, do: {:ok, count}, else: schema(path, "范围")
  end

  defp check(value, :source_key, path, _, count) when is_binary(value) and value != "" do
    if byte_size(value) <= 255 and not String.contains?(value, <<0>>) do
      {:ok, count}
    else
      limit(path, "字段过长")
    end
  end

  defp check(value, kind, path, _, count)
       when kind in [:string, :id, :title, :path] and is_binary(value) and value != "" do
    cond do
      kind in [:path, :id, :string] and JSON.units(value) > 1_024 -> limit(path, "字段过长")
      kind == :path and not valid_path?(value) -> schema(path, path_reason(path))
      kind == :title and JSON.units(value) > 2_048 -> limit(path, "字段过长")
      true -> {:ok, count}
    end
  end

  defp check(_, {:array, :collection}, path, _, _), do: schema(path, "空集合列表")
  defp check(_, {:array, _}, path, _, _), do: schema(path, "数组无效")
  defp check(_, type, path, _, _) when is_map_key(@fields, type), do: schema(path, "对象无效")

  defp check(_, _, path, _, _) do
    reason =
      case List.last(String.split(path, ".")) do
        "version" -> "版本"
        "sourceKey" -> "缺少来源键"
        "assetKey" -> "缺少资源键"
        "slug" -> "缺少 slug"
        "title" -> "缺少标题"
        "sourceCollectionKey" -> "缺少集合键"
        "codec" -> "正文编码"
        "digest" -> "缺少摘要"
        "contentKey" -> "缺少正文键"
        "nodeKey" -> "缺少节点键"
        "path" -> path_reason(path)
        _ -> "清单字段无效"
      end

    schema(path, if(String.contains?(path, ".target."), do: "缺少导航目标", else: reason))
  end

  defp closed(value, keys, path) do
    case Enum.find(Map.keys(value), &(&1 not in keys)) do
      nil -> {:ok, :pass}
      "tabs" when path == "" -> schema("tabs", "旧顶层导航")
      "token" -> schema(join(path, "token"), "禁止凭据")
      field -> schema(join(path, field), "未知字段")
    end
  end

  defp optional_fields(:page), do: ["hidden", "unlisted"]
  defp optional_fields(:link), do: ["anchor"]
  defp optional_fields(_), do: []

  defp optional_values(%{"anchor" => anchor}, :link, _, path) do
    if JSON.valid_anchor?(anchor) do
      {:ok, :pass}
    else
      schema(join(path, "anchor"), "链接锚点无效")
    end
  end

  defp optional_values(value, _, keys, path) do
    keys = keys -- ["anchor"]

    case Enum.find(keys, &(not is_boolean(Map.get(value, &1, false)))) do
      nil -> {:ok, :pass}
      "hidden" -> schema(join(path, "hidden"), "隐藏标志类型")
      "unlisted" -> schema(join(path, "unlisted"), "未列出标志类型")
    end
  end

  defp join("", key), do: key
  defp join(path, key), do: "#{path}.#{key}"
  defp path_reason("assets." <> _), do: "资源路径"
  defp path_reason(_), do: "正文路径"
  defp schema(path, reason), do: {:error, %{stage: "schema", path: path, reason: reason}}
  defp limit(path, reason), do: {:error, %{stage: "limit", path: path, reason: reason}}
end
