defmodule GroupherServer.CMS.Import.Planning.Dependencies do
  @moduledoc """
  合并同一正文的写入，核对目标引用，并计算必须原子提交的目标组。

      正文身份 / 文章映射 -> 写入去重 -> 引用与硬边 -> 连通分量
  """
  @doc "已提交单元仅提供可重新核验的引用目标。"
  def group(operations, facts) do
    pages = Enum.filter(operations, &page?/1)
    groups = Enum.group_by(pages, &(&1["articleId"] || &1["contentIdentity"]))
    identity_issues = identity_conflicts(pages)

    sharing =
      for row <- pages, MapSet.member?(facts.sharing.pending, row["contentKey"]) do
        issue(row, "sharedIdentity")
      end

    {reused, edges, write_conflicts} = merge_writes(groups)
    references = reference_index(pages, facts)
    {links, issues} = resolve(operations, references, facts)
    edges = Enum.sort(Enum.uniq(edges ++ links))
    operations = Enum.map(operations, &mark_reuse(&1, reused))

    conflicts = Enum.flat_map(operations, &comparison_issues/1)

    duplicates =
      for {_, rows} <- Enum.group_by(pages, &{&1["targetKey"], &1["contentKey"]}),
          length(rows) > 1 do
        issue(hd(rows), "duplicatePosition")
      end

    issues = conflicts ++ write_conflicts ++ issues ++ duplicates ++ identity_issues ++ sharing

    {:ok,
     %{
       units: units(facts, edges),
       operations: Enum.map(operations, &Map.drop(&1, ["link", "conflict", "retainedChanges"])),
       conflicts: Enum.sort(Enum.uniq(issues))
     }}
  end

  defp comparison_issues(%{"conflict" => nil}), do: []

  defp comparison_issues(%{"conflict" => code} = row)
       when code in ~w(retainedChanged divergentChanges) do
    dimensions = [{"content", row["contentDecision"]}, {"navigation", row["navigationDecision"]}]

    for {dimension, "conflict"} <- dimensions do
      reason =
        if dimension in row["retainedChanges"], do: "retainedChanged", else: "divergentChanges"

      Map.put(issue(row, reason), "dimension", dimension)
    end
  end

  defp comparison_issues(%{"conflict" => code} = row), do: [issue(row, code)]

  defp page?(row) do
    row["nodeType"] == "page" and row["decision"] != "skip" and row["operation"] != "conflict"
  end

  defp identity_conflicts(pages) do
    for {_, rows} <- Enum.group_by(pages, & &1["contentIdentity"]),
        length(Enum.uniq_by(rows, & &1["articleId"])) > 1 do
      issue(hd(rows), "mappingConflict")
    end
  end

  defp merge_writes(groups) do
    Enum.reduce(groups, {MapSet.new(), [], []}, fn {key, rows}, {reuse, edges, conflicts} ->
      writes = Enum.filter(rows, &(&1["contentDecision"] in ~w(create update)))
      digests = Enum.uniq_by(rows, & &1["normalizedContentDigest"])
      retained = Enum.any?(rows, &(&1["contentDecision"] == "keepLocal"))

      cond do
        length(digests) > 1 or (writes != [] and retained) ->
          {reuse, edges, [issue(hd(rows), "contradictoryWrite") | conflicts]}

        writes == [] ->
          {reuse, edges, conflicts}

        true ->
          [writer | followers] = writes
          reused = Enum.reduce(followers, reuse, &MapSet.put(&2, location(&1)))

          related =
            for row <- rows, row["targetKey"] != writer["targetKey"] do
              edge(row, writer, "content", key)
            end

          {reused, related ++ edges, conflicts}
      end
    end)
  end

  defp location(row), do: {row["targetKey"], row["sourceCollectionKey"], row["nodeKey"]}

  defp mark_reuse(row, reused) do
    if MapSet.member?(reused, location(row)) do
      Map.put(row, "contentDecision", "reuse")
    else
      row
    end
  end

  defp reference_index(pages, facts) do
    completed =
      for {{target, _, _}, binding} <- facts.bindings,
          MapSet.member?(facts.completed, target),
          binding["local"] != nil,
          binding["articleId"] != nil,
          binding["treeNodeId"] != nil do
        binding
      end

    rows = pages ++ completed

    %{
      by_node: Enum.group_by(rows, &{&1["sourceCollectionKey"], &1["nodeKey"]}),
      by_local: Enum.group_by(rows, &{&1["sourceCollectionKey"], &1["contentKey"]}),
      by_content: Enum.group_by(rows, & &1["contentKey"])
    }
  end

  defp resolve(operations, index, facts) do
    Enum.reduce(operations, {[], []}, fn row, {edges, issues} ->
      content = facts.contents[row["contentKey"]]

      links =
        cond do
          row["operation"] == "conflict" or row["decision"] == "skip" -> []
          row["link"] -> [row["link"]]
          row["contentDecision"] in ~w(create update) -> content["links"]
          true -> []
        end

      issues =
        if row["contentDecision"] in ~w(create update) and
             Enum.any?(content["assetKeys"], &(not Map.has_key?(facts.assets, &1))) do
          [issue(row, "unresolvedAsset") | issues]
        else
          issues
        end

      Enum.reduce(links, {edges, issues}, fn link, {edges, issues} ->
        case candidates(link, index, row["sourceCollectionKey"]) do
          [target] ->
            if target["treeNodeId"] == nil and target["targetKey"] != row["targetKey"] do
              {[edge(row, target, "link", target["nodeKey"]) | edges], issues}
            else
              {edges, issues}
            end

          [] ->
            {edges, [reference_issue(row, "unresolvedReference", link) | issues]}

          _ ->
            {edges, [reference_issue(row, "ambiguousReference", link) | issues]}
        end
      end)
    end)
  end

  defp candidates(%{"sourceCollectionKey" => collection, "nodeKey" => node} = link, index, _)
       when is_binary(collection) and is_binary(node) do
    Enum.filter(index.by_node[{collection, node}] || [], fn row ->
      not Map.has_key?(link, "contentKey") or row["contentKey"] == link["contentKey"]
    end)
  end

  defp candidates(%{"contentKey" => key} = link, index, collection)
       when map_size(link) == 1 and is_binary(key) and is_binary(collection) do
    case Map.get(index.by_local, {collection, key}, []) do
      [] -> index.by_content[key] || []
      local -> local
    end
  end

  defp candidates(_, _, _), do: []

  defp edge(from, to, kind, key) do
    %{
      "fromTargetKey" => from["targetKey"],
      "toTargetKey" => to["targetKey"],
      "kind" => kind,
      "key" => key
    }
  end

  defp reference_issue(row, code, link) do
    reference = Map.take(link, ~w(sourceCollectionKey nodeKey contentKey))
    Map.put(issue(row, code), "reference", reference)
  end

  defp issue(row, code) do
    row
    |> Map.take(~w(targetKey sourceCollectionKey nodeKey contentKey))
    |> Map.put("code", code)
  end

  defp units(facts, edges) do
    graph =
      Enum.reduce(edges, %{}, fn edge, acc ->
        from = edge["fromTargetKey"]
        to = edge["toTargetKey"]

        acc
        |> Map.update(from, [to], &[to | &1])
        |> Map.update(to, [from], &[from | &1])
      end)

    {units, _} =
      Enum.reduce(facts.targets, {[], MapSet.new()}, fn target, {units, seen} ->
        key = target["targetKey"]

        if MapSet.member?(seen, key) do
          {units, seen}
        else
          members = visit([key], graph, MapSet.new())
          keys = Enum.sort(members)
          dependencies = Enum.filter(edges, &MapSet.member?(members, &1["fromTargetKey"]))
          id = unit_id(facts.source_key, keys)

          unit = %{
            "unitId" => id,
            "targetKeys" => keys,
            "dependencies" => dependencies
          }

          {[unit | units], MapSet.union(seen, members)}
        end
      end)

    Enum.reverse(units)
  end

  defp unit_id(source, keys) do
    <<first::48, _::4, middle::12, _::2, last::62, _::binary>> =
      :crypto.hash(:sha256, Jason.encode!([source, keys]))

    Ecto.UUID.load!(<<first::48, 8::4, middle::12, 2::2, last::62>>)
  end

  defp visit([], _, seen), do: seen

  defp visit([key | rest], graph, seen) do
    if MapSet.member?(seen, key) do
      visit(rest, graph, seen)
    else
      visit(Map.get(graph, key, []) ++ rest, graph, MapSet.put(seen, key))
    end
  end
end
