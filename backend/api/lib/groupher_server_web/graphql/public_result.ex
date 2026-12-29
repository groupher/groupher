defmodule GroupherServerWeb.GraphQL.PublicResult do
  @moduledoc "命令 -> 回执 -> 响应扩展。将已确认的命令提交结果置于选集之外，保留 GraphQL 部分数据和错误。"
  use Absinthe.Phase

  def run(%{execution: %{context: %{public_operations: operations}}} = bp, _) do
    case Map.values(operations) do
      [%{effect: :write}] -> command_result(bp)
      _ -> {:ok, bp}
    end
  end

  def run(bp, _), do: {:ok, bp}

  @markdown_limit 20_000

  def markdown(%{markdown: value}, %{context: %{public_operations: _}}) when is_binary(value) do
    {:ok, String.slice(value, 0, @markdown_limit)}
  end

  def markdown(body, _), do: {:ok, Map.get(body, :markdown)}

  def truncated(%{markdown: value}, %{context: %{public_operations: _}}) when is_binary(value) do
    {:ok, String.length(value) > @markdown_limit}
  end

  def truncated(_, _), do: {:ok, false}

  def links({:ok, entries}, %{public_operations: _}) when length(entries) > 100 do
    {:error, "More than 100 relations. Narrow the requested resource."}
  end

  def links(result, _), do: result

  def bounded_groups({:ok, groups}, %{public_operations: _}) do
    if length(groups) > 10 or Enum.any?(groups, &(length(&1.tags) > 20)) do
      {:error, "Community tag groups exceed the external result limit"}
    else
      {:ok, groups}
    end
  end

  def bounded_groups(result, _), do: result

  def tree(tree, context) do
    if context[:public_operations] && nodes_remaining(tree.tabs, 0, 100) < 0 do
      {:error, "Document tree exceeds external result limits"}
    else
      {:ok, tree}
    end
  end

  defp nodes_remaining([], _, remaining), do: remaining
  defp nodes_remaining(_, depth, remaining) when depth > 7 or remaining < 1, do: -1

  defp nodes_remaining([node | rest], depth, remaining) do
    children = Map.get(node, :groups, []) ++ Map.get(node, :pages, []) ++ Map.get(node, :pins, [])
    nodes_remaining(rest, depth, nodes_remaining(children, depth + 1, remaining - 1))
  end

  def cover(cover, context) do
    if context[:public_operations] &&
         (length(cover.cards) > 10 or length(cover.pinned_docs) > 10 or
            Enum.any?(cover.cards, &(length(&1.items) > 10))) do
      {:error, "Document cover exceeds external result limits"}
    else
      {:ok, cover}
    end
  end

  defp command_result(bp) do
    outcome = GroupherServer.CommandPipeline.Outcome.outcome() || :unknown
    result = Map.put(bp.result, :extensions, %{command: outcome})
    {:ok, %{bp | result: result}}
  end
end
