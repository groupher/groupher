defmodule GroupherServer.CMS.Import.NativePackage.Content do
  @moduledoc """
  校验 Plate 原文与包内引用，保留图片扩展和资源阻断信息。

      正文原始字节 -> Plate 结构和引用检查 -> 正文校验结果及资源阻断
  """

  alias GroupherServer.CMS
  alias CMS.Artiment.BodyBag
  alias CMS.Import.NativePackage.JSON

  def validate(bytes, path, index) do
    with {:ok, ast} <- JSON.decode(bytes, path),
         {:ok, ast} <- plate(ast, path),
         {:ok, blockers} <- walk(ast, path, Map.put(index, :top_level, true), []) do
      {:ok, %{ast: ast, blockers: Enum.reverse(blockers)}}
    end
  end

  defp plate([_ | _] = ast, path) do
    case BodyBag.validate_ast(ast) do
      {:ok, _} = result ->
        result

      {:error, _} ->
        if count_nodes(ast) > 20_000 do
          limit(path, "too_many_nodes")
        else
          invalid(path, "正文结构无效")
        end
    end
  end

  defp plate(_, path), do: invalid(path, "正文结构无效")

  defp count_nodes(value) when is_map(value) do
    own = if Map.has_key?(value, "type") or Map.has_key?(value, "text"), do: 1, else: 0
    own + count_nodes(Map.values(value))
  end

  defp count_nodes(values) when is_list(values) do
    Enum.reduce(values, 0, &(count_nodes(&1) + &2))
  end

  defp count_nodes(_), do: 0

  defp walk(nodes, path, index, blockers) do
    nodes
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, blockers}, fn {node, i}, {:ok, acc} ->
      at = "#{path}.#{i}"

      with {:ok, next} <- check_node(node, at, index, acc),
           {:ok, nested} <-
             walk(
               Map.get(node, "children", []),
               "#{at}.children",
               %{index | top_level: false},
               next
             ) do
        {:cont, {:ok, nested}}
      else
        error -> {:halt, error}
      end
    end)
  end

  defp check_node(%{"anchor" => _} = node, path, _, _) when not is_map_key(node, "type") do
    invalid("#{path}.anchor", "链接锚点无效")
  end

  defp check_node(%{"type" => type, "anchor" => _}, path, _, _) when type != "a" do
    invalid("#{path}.anchor", "链接锚点无效")
  end

  defp check_node(%{"type" => "img"} = node, path, index, blockers) do
    key = node["assetKey"]

    cond do
      not Map.has_key?(index.assets, key) ->
        invalid("#{path}.assetKey", "缺失图片引用")

      not index.top_level or
        Enum.any?(Map.keys(node), &(&1 not in ~w(assetKey type children id _id))) or
        Enum.any?(Map.take(node, ~w(id _id)), fn {_, value} -> not is_binary(value) end) or
          node["children"] != [%{"text" => ""}] ->
        invalid(path, "图片节点无效")

      MapSet.member?(index.png_keys, key) ->
        {:ok, blockers}

      true ->
        {:ok, [%{reason: "不支持或损坏的图片资源", path: path} | blockers]}
    end
  end

  defp check_node(%{"type" => "a", "anchor" => anchor} = node, path, index, blockers) do
    if JSON.valid_anchor?(anchor) and not Map.has_key?(node, "url") do
      check_node(Map.delete(node, "anchor"), path, index, blockers)
    else
      invalid("#{path}.anchor", "链接锚点无效")
    end
  end

  defp check_node(%{"type" => "a", "target" => target, "url" => _}, path, _, _)
       when target not in ["_blank", "_self"] do
    invalid("#{path}.target", "正文链接目标无效")
  end

  defp check_node(%{"type" => "a", "url" => url}, path, _, blockers) do
    with {:ok, :pass} <- external(url, "#{path}.url"), do: {:ok, blockers}
  end

  defp check_node(%{"type" => "a"} = node, path, index, blockers) do
    with {:ok, :pass} <- target(node["target"], "#{path}.target", index), do: {:ok, blockers}
  end

  defp check_node(node, path, _, blockers) do
    icon = node["icon"]

    if Enum.any?(~w(url src href), &Map.has_key?(node, &1)) or
         (is_map(icon) and Map.has_key?(icon, "src")) do
      invalid(path, "危险 URL")
    else
      {:ok, blockers}
    end
  end

  defp external(url, path) when is_binary(url) do
    cond do
      not Regex.match?(~r{^https?://[^/]}i, url) or Regex.match?(~r{^https?://[^/]*@}i, url) ->
        invalid(path, "危险 URL")

      JSON.units(url) > 2_048 ->
        limit(path, "URL 过长")

      Regex.match?(~r/[\s\p{Z}\p{Cc}\\]/u, url) ->
        invalid(path, "危险 URL")

      true ->
        case URI.new(url) do
          {:ok, %URI{scheme: scheme, host: host, userinfo: nil}}
          when scheme in ["http", "https"] and is_binary(host) and host != "" ->
            {:ok, :pass}

          _ ->
            invalid(path, "危险 URL")
        end
    end
  end

  defp external(_, path), do: invalid(path, "危险 URL")

  defp target(value, path, index) when is_map(value) do
    keys = Map.keys(value) |> Enum.sort()
    unknown = keys -- ~w(contentKey sourceCollectionKey nodeKey)

    cond do
      unknown != [] ->
        invalid("#{path}.#{hd(unknown)}", "正文链接目标无效")

      keys not in [
        ["contentKey"],
        ["nodeKey", "sourceCollectionKey"],
        ["contentKey", "nodeKey", "sourceCollectionKey"]
      ] ->
        invalid(path, "正文链接目标无效")

      Enum.any?(Map.values(value), &(not is_binary(&1) or &1 == "")) ->
        invalid(path, "正文链接目标无效")

      Enum.any?(Map.values(value), &(JSON.units(&1) > 1_024)) ->
        invalid(path, "正文链接目标无效")

      keys == ["contentKey"] ->
        if Map.has_key?(index.contents, value["contentKey"]) do
          {:ok, :pass}
        else
          invalid("#{path}.contentKey", "缺失正文内容键链接")
        end

      true ->
        case index.pages[{value["sourceCollectionKey"], value["nodeKey"]}] do
          nil ->
            invalid("#{path}.nodeKey", "缺失跨集合正文链接")

          key
          when is_map_key(value, "contentKey") and key != :erlang.map_get("contentKey", value) ->
            invalid("#{path}.contentKey", "目标与正文不一致")

          _ ->
            {:ok, :pass}
        end
    end
  end

  defp target(_, path, _), do: invalid(path, "正文链接目标无效")
  defp invalid(path, reason), do: {:error, %{stage: "semantic", reason: reason, path: path}}
  defp limit(path, reason), do: {:error, %{stage: "limit", reason: reason, path: path}}
end
