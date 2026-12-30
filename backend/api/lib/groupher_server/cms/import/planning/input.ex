defmodule GroupherServer.CMS.Import.Planning.Input do
  @moduledoc """
  校验目标、映射和决定的身份边界，索引由服务端核验的来源清单。

      Dataset / 目标 / 绑定 / 已提交单元 -> 稳定键索引 -> 余下目标
  """
  @mapping_actions ~w(confirmMapping confirmMappingKeepLocal confirmMappingUseSource)
  @actions ~w(keepLocal useSource skip independentCopy share) ++ @mapping_actions
  @invalid {:error, :import_input_invalid}

  @doc "只接受明确指向已有集合或新建请求的目标。"
  def validate(%{
        "dataset" =>
          %{
            "schemaVersion" => 2,
            "source" => source,
            "codecVersion" => codec,
            "parserVersion" => parser,
            "collections" => collections,
            "contents" => contents,
            "assets" => assets
          } = dataset,
        "targets" => targets,
        "decisions" => decisions,
        "bindings" => bindings,
        "completedUnits" => units
      })
      when is_map(source) and is_binary(codec) and is_binary(parser) and is_list(targets) and
             is_list(decisions) and is_list(bindings) and is_list(units) do
    with {:ok, source_key} <- source_key(source),
         {:ok, collections} <- index(collections, & &1["sourceCollectionKey"]),
         {:ok, contents} <- index(contents, & &1["contentKey"]),
         {:ok, assets} <- index(assets, & &1["assetKey"]),
         {:ok, target_index} <- index(targets, & &1["targetKey"]),
         true <- valid_targets?(targets, collections),
         {:ok, completed} <- completed_keys(units),
         {:ok, decisions_by_key} <- index(decisions, &decision_key/1),
         true <- valid_decisions?(decisions, target_index, contents),
         {:ok, bindings} <- index(bindings, &binding_key/1),
         true <- valid_bindings?(bindings, target_index, completed),
         {:ok, :pass} <- authorized(bindings) do
      pending = Enum.reject(targets, &MapSet.member?(completed, &1["targetKey"]))
      decisions = Enum.reject(decisions, &MapSet.member?(completed, &1["targetKey"]))

      {:ok,
       %{
         dataset: dataset,
         source_key: source_key,
         collections: collections,
         contents: contents,
         assets: assets,
         targets: Enum.sort_by(pending, & &1["targetKey"]),
         decisions: Enum.sort_by(decisions, &decision_key/1),
         actions:
           Map.new(decisions_by_key, fn {key, decision} -> {key, action(decision["action"])} end),
         confirmations:
           MapSet.new(
             for {key, row} <- decisions_by_key, row["action"] in @mapping_actions, do: key
           ),
         bindings: bindings,
         completed: completed
       }}
    else
      {:error, _} = error -> error
      _ -> @invalid
    end
  end

  def validate(_), do: @invalid

  defp source_key(%{"platform" => "archive", "sourceKey" => key})
       when is_binary(key) and key != "" do
    {:ok, key}
  end

  defp source_key(%{
         "platform" => "github",
         "repo" => repo,
         "branch" => branch,
         "contentRoot" => root
       })
       when is_binary(repo) and is_binary(branch) and is_binary(root) do
    {:ok, Jason.encode!(["github", repo, branch, root])}
  end

  defp source_key(_), do: @invalid

  defp index(values, key) when is_list(values) do
    Enum.reduce_while(values, {:ok, %{}}, fn row, {:ok, acc} ->
      if is_map(row) do
        id = key.(row)

        if valid_key?(id) and not Map.has_key?(acc, id) do
          {:cont, {:ok, Map.put(acc, id, row)}}
        else
          {:halt, @invalid}
        end
      else
        {:halt, @invalid}
      end
    end)
  end

  defp index(_, _), do: @invalid

  defp valid_key?(key) when is_tuple(key), do: Enum.all?(Tuple.to_list(key), &valid_key?/1)
  defp valid_key?(key), do: is_binary(key) and key != ""

  defp binding_key(row), do: {row["targetKey"], row["sourceCollectionKey"], row["nodeKey"]}

  defp valid_targets?(targets, collections) do
    ids = Enum.map(targets, &target_identity/1)

    length(targets) in 1..300 and nil not in ids and Enum.uniq(ids) == ids and
      Enum.all?(targets, fn target ->
        keys = target["sourceCollectionKeys"]

        is_list(keys) and keys != [] and Enum.uniq(keys) == keys and
          Enum.all?(keys, &Map.has_key?(collections, &1))
      end)
  end

  defp target_identity(%{"existingCollectionId" => id} = row)
       when is_binary(id) and id != "" and not is_map_key(row, "newCollectionSpec") do
    {:existing, id}
  end

  defp target_identity(%{"newCollectionSpec" => %{"requestKey" => key}} = row)
       when is_binary(key) and key != "" and not is_map_key(row, "existingCollectionId") do
    {:new, key}
  end

  defp target_identity(_), do: nil

  defp completed_keys(units) do
    Enum.reduce_while(units, {:ok, MapSet.new()}, fn
      %{"unitId" => id, "targetKeys" => keys}, {:ok, seen}
      when is_binary(id) and is_list(keys) and keys != [] ->
        next = MapSet.union(seen, MapSet.new(keys))

        if Enum.all?(keys, &valid_key?/1) and
             MapSet.size(next) == MapSet.size(seen) + length(keys) do
          {:cont, {:ok, next}}
        else
          {:halt, @invalid}
        end

      _, _ ->
        {:halt, @invalid}
    end)
  end

  @doc "确认已有映射与解决正文冲突是两个阶段，原决定仍保存在计划中。"
  def mapping_actions, do: @mapping_actions

  defp action("confirmMapping"), do: nil
  defp action("confirmMappingKeepLocal"), do: "keepLocal"
  defp action("confirmMappingUseSource"), do: "useSource"
  defp action(value), do: value

  def decision_key(%{"contentKey" => content} = row), do: {row["targetKey"], content}
  def decision_key(row), do: binding_key(row)

  defp valid_decisions?(decisions, targets, contents) do
    Enum.all?(decisions, fn row ->
      target = targets[row["targetKey"]]
      content = row["contentKey"]

      cond do
        is_nil(target) ->
          false

        Map.has_key?(row, "contentKey") ->
          map_size(row) == 3 and row["action"] in @actions and Map.has_key?(contents, content) and
            (row["action"] not in @mapping_actions or
               contents[content]["identity"] == "unresolved")

        true ->
          map_size(row) == 4 and row["action"] in ~w(keepLocal useSource) and
            row["sourceCollectionKey"] in target["sourceCollectionKeys"]
      end
    end)
  end

  defp valid_bindings?(bindings, targets, completed) do
    Enum.all?(bindings, fn {{key, _, _}, row} ->
      (MapSet.member?(completed, key) or
         match?(%{"existingCollectionId" => _}, targets[key])) and
        is_boolean(row["authorized"]) and
        Enum.all?(["base", "local", "retained"], &(is_nil(row[&1]) or is_map(row[&1])))
    end)
  end

  defp authorized(bindings) do
    if Enum.all?(bindings, fn {_, row} -> row["authorized"] end) do
      {:ok, :pass}
    else
      {:error, :import_forbidden}
    end
  end
end
