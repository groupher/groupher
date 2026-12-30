defmodule GroupherServer.CMS.DocTree.Workflows.Import.ReferenceScope do
  @moduledoc """
  以整份冻结计划判定歧义，同时只为本单元实际引用的外部页面增加读取锁。

      冻结计划 -> 判定引用是否唯一 -> 提取本单元引用的外部页面及目标集合
  """
  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.DocTree.Workflows.Import.References
  alias CMS.Import.{Plans, Targets}
  alias CMS.Import.Model.Job.Target

  def prepare(locked, operations) do
    with {:ok, {snapshot, _}} <- Plans.snapshot(locked.job),
         {:ok, rows} <- referenced_rows(locked.dataset, operations, snapshot),
         {:ok, targets} <- external_targets(locked, rows) do
      {:ok, %{rows: rows, targets: targets}}
    end
  end

  defp referenced_rows(dataset, operations, snapshot) do
    selected = MapSet.new(operations, & &1["targetKey"])
    all = snapshot["plan"]["operations"]
    planned = MapSet.new(all, & &1["targetKey"])

    previous =
      for row <- snapshot["bindings"],
          not MapSet.member?(planned, row["targetKey"]),
          is_binary(row["articleId"]),
          is_binary(row["treeNodeId"]),
          not is_nil(row["local"]) do
        Map.merge(row, %{"nodeType" => "page", "plannedNodeId" => row["treeNodeId"]})
      end

    index = References.index(all ++ previous, %{})
    contents = Map.new(dataset["contents"], &{&1["contentKey"], &1["links"]})
    links = navigation_links(dataset["collections"])

    Enum.reduce_while(operations, {:ok, []}, fn row, {:ok, acc} ->
      source = row["sourceCollectionKey"]

      refs =
        cond do
          row["contentDecision"] in ~w(create update) -> contents[row["contentKey"]]
          row["nodeType"] == "link" -> [links[{source, row["nodeKey"]}]]
          true -> []
        end

      case destinations(refs, source, index, selected, acc) do
        {:ok, rows} -> {:cont, {:ok, rows}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, rows} -> {:ok, Enum.uniq_by(rows, &{&1["targetKey"], &1["plannedNodeId"]})}
      error -> error
    end
  end

  defp navigation_links(collections) do
    for collection <- collections,
        {key, ref} <- links(collection["tabs"]),
        into: %{} do
      {{collection["sourceCollectionKey"], key}, ref}
    end
  end

  defp links(nodes) do
    Enum.flat_map(nodes, fn
      %{"type" => "link", "nodeKey" => key, "target" => target} -> [{key, target}]
      node -> links(node["groups"] || node["pages"] || [])
    end)
  end

  defp destinations(refs, source, index, selected, acc) do
    Enum.reduce_while(refs, {:ok, acc}, fn ref, {:ok, rows} ->
      case References.locate(ref, source, index) do
        {:ok, row} ->
          if MapSet.member?(selected, row["targetKey"]) do
            {:cont, {:ok, rows}}
          else
            if is_binary(row["articleId"]) and is_binary(row["treeNodeId"]) do
              {:cont, {:ok, [row | rows]}}
            else
              {:halt, {:error, :import_intent_conflict}}
            end
          end

        {:error, _} = error ->
          {:halt, error}
      end
    end)
  end

  defp external_targets(_, []), do: {:ok, []}

  defp external_targets(locked, rows) do
    keys = Enum.uniq(Enum.map(rows, & &1["targetKey"]))
    completed = Targets.completed(locked.job)
    previous = Map.new(completed, &{&1.target_key, &1})

    current =
      Repo.all(
        from(t in Target,
          where:
            t.job_id == ^locked.job.id and t.plan_revision == ^locked.job.plan_revision and
              t.community_id == ^locked.job.community_id and t.target_key in ^keys,
          order_by: t.target_key,
          lock: "FOR UPDATE"
        )
      )
      |> Map.new(&{&1.target_key, &1})

    targets = Map.merge(current, previous) |> Map.take(keys) |> Map.values()

    if length(targets) == length(keys) and Enum.all?(targets, &is_binary(&1.collection_id)) do
      {:ok, targets}
    else
      {:error, :import_intent_conflict}
    end
  end
end
