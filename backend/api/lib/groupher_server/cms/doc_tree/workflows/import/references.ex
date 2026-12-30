defmodule GroupherServer.CMS.DocTree.Workflows.Import.References do
  @moduledoc """
  由已授权的目标集合及稳定逻辑节点生成导航地址，拒绝未解析或歧义引用。

      来源节点或正文键 -> 唯一目标节点 -> 集合地址与锚点 -> 校验正文链接
  """
  alias GroupherServer.CMS
  alias CMS.Import.{NativePackage.JSON, Planning.Navigation}

  def node_id(nil), do: nil

  def node_id(row) do
    row["plannedNodeId"]
  end

  def pin_id(row) do
    Navigation.digest([node_id(row), "pin"])
  end

  def index(operations, trees) do
    pages =
      Enum.filter(operations, fn row ->
        row["nodeType"] == "page" and row["decision"] != "skip" and
          row["operation"] not in ["conflict", "removalCandidate"] and
          is_binary(row["plannedNodeId"])
      end)

    %{
      trees: trees,
      by_node: Enum.group_by(pages, &{&1["sourceCollectionKey"], &1["nodeKey"]}),
      by_local: Enum.group_by(pages, &{&1["sourceCollectionKey"], &1["contentKey"]}),
      by_content: Enum.group_by(pages, & &1["contentKey"])
    }
  end

  def resolve(ref, source, index) do
    with {:ok, row} <- locate(ref, source, index), do: href(row, index)
  end

  def locate(%{"sourceCollectionKey" => source, "nodeKey" => key} = ref, _, index)
      when is_binary(source) and is_binary(key) do
    with [row] <- index.by_node[{source, key}],
         true <- not Map.has_key?(ref, "contentKey") or ref["contentKey"] == row["contentKey"] do
      {:ok, row}
    else
      _ -> {:error, :import_intent_conflict}
    end
  end

  def locate(%{"contentKey" => key} = ref, source, index)
      when map_size(ref) == 1 and is_binary(source) and is_binary(key) do
    case Map.get(index.by_local, {source, key}, []) do
      [row] -> {:ok, row}
      [] -> unique_global(index.by_content[key])
      _ -> {:error, :import_intent_conflict}
    end
  end

  def locate(_, _, _), do: {:error, :import_intent_conflict}

  defp unique_global([row]), do: {:ok, row}
  defp unique_global(_), do: {:error, :import_intent_conflict}

  def href(row, index) do
    with %{community: %{slug: slug}, slug: collection} <- index.trees[row["targetKey"]],
         true <- is_binary(slug) and is_binary(collection) and collection != "" do
      query = URI.encode_query([{"collection", collection}, {"node", node_id(row)}], :rfc3986)
      {:ok, "/#{URI.encode(slug, &URI.char_unreserved?/1)}/doc?" <> query}
    else
      _ -> {:error, :import_intent_conflict}
    end
  end

  @doc "锚点属于链接节点，保留来源字符串及已有百分号编码。"
  def with_anchor(href, nil), do: {:ok, href}

  def with_anchor(href, anchor) when is_binary(anchor) and anchor != "" do
    if String.valid?(anchor) and JSON.valid_anchor?(anchor) do
      {:ok, href <> "#" <> anchor}
    else
      {:error, :import_intent_conflict}
    end
  end

  def with_anchor(_, _), do: {:error, :import_intent_conflict}

  def verify_body([], _, _, _), do: {:ok, :pass}

  def verify_body(links, body, source, index) do
    with {:ok, nodes} when is_list(nodes) <- Jason.decode(body["json"] || body[:json]),
         {:ok, expected} <- destinations(links, source, index),
         {:ok, actual} <- body_destinations(links_in(nodes)),
         true <- Enum.all?(expected, &(&1 in actual)),
         true <- Enum.all?(actual, &(&1 in expected)) do
      {:ok, :pass}
    else
      _ -> {:error, :import_intent_conflict}
    end
  end

  # 清单 links 只描述目标身份。锚点从 Publisher 的原始链接读取。
  defp body_destinations(hrefs) do
    Enum.reduce_while(hrefs, {:ok, []}, fn href, {:ok, acc} ->
      case String.split(href, "#", parts: 2) do
        [base] ->
          {:cont, {:ok, [base | acc]}}

        [base, anchor] ->
          case with_anchor(base, anchor) do
            {:ok, ^href} -> {:cont, {:ok, [base | acc]}}
            {:error, _} = error -> {:halt, error}
          end
      end
    end)
  end

  defp destinations(links, source, index) do
    Enum.reduce_while(links, {:ok, []}, fn link, {:ok, acc} ->
      case resolve(link, source, index) do
        {:ok, href} -> {:cont, {:ok, [href | acc]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp links_in(nodes) do
    Enum.flat_map(nodes, fn node ->
      href = node["url"]
      children = links_in(node["children"] || [])

      if node["type"] == "a" and is_binary(href) and String.starts_with?(href, "/") do
        [href | children]
      else
        children
      end
    end)
  end
end
