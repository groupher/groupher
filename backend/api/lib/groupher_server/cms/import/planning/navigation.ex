defmodule GroupherServer.CMS.Import.Planning.Navigation do
  @moduledoc """
  在来源集合内保留节点身份、父子关系和顺序，正文只按独立内容键引用。

      来源集合 -> 有序节点 -> 目标内导航身份 -> 目录摘要
  """
  @doc "展开选定集合，补充源端已消失的映射作为撤下候选。"
  def collect(facts) do
    nodes =
      for target <- facts.targets,
          key <- target["sourceCollectionKeys"],
          collection = facts.collections[key],
          node <- flatten(collection, target["targetKey"], facts.actions) do
        Map.put(node, :target, target["targetKey"])
      end

    selected = MapSet.new(nodes, &{&1.target, &1.collection, &1.key})

    scopes =
      for target <- facts.targets, key <- target["sourceCollectionKeys"], into: MapSet.new() do
        {target["targetKey"], key}
      end

    removed =
      for {{target, collection, key} = id, binding} <- Enum.sort(facts.bindings),
          MapSet.member?(scopes, {target, collection}),
          not MapSet.member?(selected, id) do
        %{
          target: target,
          collection: collection,
          key: key,
          content: binding["contentKey"],
          kind: "removed",
          parent: nil,
          index: nil,
          digest: nil,
          order_normalized: false,
          pinned: false,
          link: nil
        }
      end

    if MapSet.size(selected) == length(nodes) do
      {:ok, nodes ++ removed}
    else
      {:error, :import_input_invalid}
    end
  end

  defp flatten(collection, target, actions) do
    collection_key = collection["sourceCollectionKey"]
    nodes = children(collection["tabs"], collection_key, nil)
    pages = Map.new(nodes, &{&1.key, &1.content})
    pins = MapSet.new(collection["pins"], & &1["nodeKey"])

    indexes =
      collection["pins"]
      |> Enum.reject(fn pin -> actions[{target, pages[pin["nodeKey"]]}] == "skip" end)
      |> Enum.with_index()
      |> Map.new(fn {pin, index} -> {pin["nodeKey"], index} end)

    Enum.map(nodes, fn node ->
      facts = node.facts ++ [indexes[node.key], node.link_target]

      node
      |> Map.drop([:facts, :link_target])
      |> Map.put(:digest, digest(facts))
      |> Map.put(:baseline, baseline(facts))
      |> Map.put(:pinned, MapSet.member?(pins, node.key))
    end)
  end

  defp baseline([kind, key, parent, index, title, content, hidden, unlisted, pin, link]) do
    target =
      if link do
        [collection, node, content_key, _] = link
        %{"sourceCollectionKey" => collection, "nodeKey" => node, "contentKey" => content_key}
      end

    %{
      "nodeType" => kind,
      "nodeKey" => key,
      "parentKey" => parent,
      "index" => index,
      "title" => title,
      "contentKey" => content,
      "hidden" => hidden,
      "unlisted" => unlisted,
      "pinIndex" => pin,
      "target" => target,
      "anchor" => link && List.last(link)
    }
  end

  @doc "按 Group、Page/Link 两段稳定排列，保留每段内的原始顺序。"
  def ordered(nodes) do
    {groups, leaves} = Enum.split_with(nodes, &(&1["type"] == "group"))
    groups ++ leaves
  end

  defp children(nodes, collection, parent) do
    nodes
    |> ordered()
    |> Enum.with_index()
    |> Enum.flat_map(fn {node, index} ->
      key = node["nodeKey"]
      kind = node["type"] || if(Map.has_key?(node, "groups"), do: "tab", else: "group")
      link = node["target"]

      target =
        if kind == "link" do
          [link["sourceCollectionKey"], link["nodeKey"], link["contentKey"], node["anchor"]]
        end

      facts = [
        kind,
        key,
        parent,
        index,
        node["title"],
        node["contentKey"],
        node["hidden"] == true,
        node["unlisted"] == true
      ]

      children = node["groups"] || node["pages"] || []

      row = %{
        collection: collection,
        key: key,
        kind: kind,
        parent: parent,
        index: index,
        content: node["contentKey"],
        facts: facts,
        link_target: target,
        order_normalized: children != ordered(children),
        link: link
      }

      [row | children(children, collection, key)]
    end)
  end

  @doc "固定顺序的 JSON 数组摘要，供本地导航与来源使用同一算法。"
  def digest(facts) do
    :crypto.hash(:sha256, Jason.encode!(facts)) |> Base.encode16(case: :lower)
  end
end
