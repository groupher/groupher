defmodule GroupherServer.CMS.Import.Planning.Sharing do
  @moduledoc """
  识别来源中共用同一正文键的正式位置，要求所有新位置采用一致的决定。

      来源位置 -> 目标映射复核 -> 共享预览 / 明确独立副本 / 待确认
  """

  @doc "同一来源位置多次导入仍按目标隔离。不同来源位置共用正文时先保留共享身份。"
  def resolve(nodes, facts) do
    pages =
      Enum.filter(nodes, fn node ->
        node.kind == "page" and facts.actions[{node.target, node.content}] != "skip"
      end)

    grouped = Enum.group_by(pages, & &1.content)
    initial = %{shared: MapSet.new(), pending: MapSet.new()}

    Enum.reduce_while(grouped, {:ok, initial}, fn {key, rows}, {:ok, state} ->
      case resolve_group(key, rows, facts, state) do
        {:ok, next} -> {:cont, {:ok, next}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp resolve_group(key, rows, facts, state) do
    positions = MapSet.new(rows, &{&1.collection, &1.key})
    targets = MapSet.new(rows, & &1.target)
    actions = Enum.map(rows, &facts.actions[{&1.target, key}])

    ids =
      Enum.map(rows, fn node ->
        facts.bindings[{node.target, node.collection, node.key}]["articleId"]
      end)

    cond do
      facts.contents[key]["identity"] == "unresolved" ->
        {:ok, state}

      MapSet.size(targets) < 2 and "share" in actions ->
        {:error, :import_input_invalid}

      MapSet.size(targets) < 2 or MapSet.size(positions) < 2 ->
        {:ok, state}

      Enum.all?(ids, &is_nil/1) ->
        new_group(key, actions, state)

      nil in ids ->
        {:error, :import_intent_conflict}

      true ->
        mapped_group(key, ids, actions, state)
    end
  end

  defp new_group(key, actions, state) do
    choices = Enum.uniq(actions) -- [nil]

    case {choices, nil in actions} do
      {["share"], false} ->
        {:ok, %{state | shared: MapSet.put(state.shared, key)}}

      {["independentCopy"], false} ->
        {:ok, state}

      {[], _} ->
        pending(key, state)

      {[choice], true} when choice in ["share", "independentCopy"] ->
        pending(key, state)

      _ ->
        {:error, :import_input_invalid}
    end
  end

  defp mapped_group(key, ids, actions, state) do
    cond do
      "independentCopy" in actions ->
        {:error, :import_intent_conflict}

      "share" in actions and Enum.any?(actions, &(&1 != "share")) ->
        {:error, :import_intent_conflict}

      length(Enum.uniq(ids)) == 1 ->
        {:ok, %{state | shared: MapSet.put(state.shared, key)}}

      "share" in actions ->
        {:error, :import_intent_conflict}

      true ->
        {:ok, state}
    end
  end

  defp pending(key, state) do
    {:ok,
     %{state | shared: MapSet.put(state.shared, key), pending: MapSet.put(state.pending, key)}}
  end
end
