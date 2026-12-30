defmodule GroupherServer.CMS.Import.References do
  @moduledoc """
  按单元及正文键返回已授权的站内目标和已暂存的稳定图片引用。

      执行单元 -> 定位获准节点和图片 -> 正文键对应的重建引用
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, Repo}
  alias CMS.Import.{Datasets, DocAssets.Resource, Model.Job.Target, Plans, Targets}
  alias CMS.Model.{Article, Community, DocsCollection, DocsTreeNode}

  def resolve(job, attempt) do
    with {:ok, {snapshot, _}} <- Plans.snapshot(job),
         plan = snapshot["plan"],
         {:ok, {dataset, _}} <- Datasets.read(job),
         %{"targetKeys" => keys} <- Enum.find(plan["units"], &(&1["unitId"] == attempt.unit_id)) do
      operations = plan["operations"]

      writes =
        Enum.filter(operations, fn row ->
          row["targetKey"] in keys and row["contentDecision"] in ["create", "update"] and
            row["decision"] != "skip"
        end)

      by_key = Map.new(dataset["contents"], &{&1["contentKey"], &1})
      index = destinations(job, operations, snapshot["bindings"])
      assets = staged(job, keys)
      resolve_writes(writes, by_key, index, assets)
    else
      {:error, _} = error -> error
      _ -> {:error, :import_intent_conflict}
    end
  end

  defp resolve_writes(writes, contents, index, assets) do
    Enum.reduce_while(writes, {:ok, %{}}, fn row, {:ok, acc} ->
      key = row["contentKey"]
      content = contents[key]
      refs = Map.get(assets, {row["targetKey"], key}, %{})
      source = row["sourceCollectionKey"]

      with false <- Map.has_key?(acc, key),
           {:ok, links} <- linked(content["links"], source, index) do
        result = %{
          "links" => links,
          "assets" => Map.take(refs, content["assetKeys"]),
          "sourceCollectionKey" => source
        }

        {:cont, {:ok, Map.put(acc, key, result)}}
      else
        _ -> {:halt, {:error, :import_intent_conflict}}
      end
    end)
  end

  defp linked(refs, source, index) do
    Enum.reduce_while(refs, {:ok, []}, fn ref, {:ok, acc} ->
      case candidates(ref, source, index) do
        [{_, destination}] when is_map(destination) -> {:cont, {:ok, [destination | acc]}}
        _ -> {:halt, {:error, :import_intent_conflict}}
      end
    end)
    |> case do
      {:ok, links} -> {:ok, links |> Enum.reverse() |> Enum.uniq()}
      error -> error
    end
  end

  defp candidates(%{"sourceCollectionKey" => collection, "nodeKey" => node} = ref, _, index) do
    Enum.filter(index[{collection, node}] || [], fn {row, _} ->
      row["contentKey"] == ref["contentKey"]
    end)
  end

  defp candidates(%{"contentKey" => key} = ref, source, index) when map_size(ref) == 1 do
    rows = index[key] || []

    case Enum.filter(rows, fn {row, _} -> row["sourceCollectionKey"] == source end) do
      [] -> rows
      local -> local
    end
  end

  defp candidates(_, _, _), do: []

  defp staged(job, keys) do
    Repo.all(
      from(r in Resource,
        where:
          r.job_id == ^job.id and r.actor_id == ^job.actor_id and
            r.community_id == ^job.community_id and r.plan_revision == ^job.plan_revision and
            r.target_key in ^keys and r.status in [:staged, :bound],
        select: {r.target_key, r.content_key, r.asset_key, r.public_ref}
      )
    )
    |> Enum.group_by(fn {target, key, _, _} -> {target, key} end, fn {_, _, asset, ref} ->
      {asset, ref}
    end)
    |> Map.new(fn {identity, items} -> {identity, Map.new(items)} end)
  end

  defp destinations(job, operations, bindings) do
    current = MapSet.new(operations, & &1["targetKey"])
    completed = Enum.reject(Targets.completed(job), &MapSet.member?(current, &1.target_key))
    keys = MapSet.new(completed, & &1.target_key)

    previous =
      for row <- bindings,
          MapSet.member?(keys, row["targetKey"]),
          is_binary(row["articleId"]),
          is_binary(row["treeNodeId"]),
          row["local"] != nil do
        Map.put(row, "plannedNodeId", row["treeNodeId"])
      end

    rows =
      Enum.filter(operations, fn row ->
        row["nodeType"] == "page" and row["decision"] != "skip" and
          row["operation"] not in ["conflict", "removalCandidate"] and
          is_binary(row["plannedNodeId"])
      end)

    targets =
      Repo.all(
        from(t in Target,
          left_join: c in DocsCollection,
          on: c.id == t.collection_id and c.community_id == t.community_id,
          where:
            t.job_id == ^job.id and t.plan_revision == ^job.plan_revision and
              t.community_id == ^job.community_id and is_nil(c.archived_at),
          select: {t, c.slug}
        )
      )
      |> Map.new(fn {target, slug} -> {target.target_key, {target, slug}} end)

    rows = rows ++ previous
    targets = add_completed(targets, completed, job.community_id)
    ids = Enum.map(rows, & &1["articleId"]) |> Enum.reject(&is_nil/1)

    articles =
      Repo.all(from(a in Article, where: a.id in ^ids and a.thread == :doc))
      |> Map.new(&{&1.id, &1})

    nodes =
      Repo.all(
        from(n in DocsTreeNode,
          where:
            n.community_id == ^job.community_id and n.stage == :draft and n.type == :page and
              n.doc_id in ^ids,
          select: {n.collection_id, n.node_id, n.doc_id}
        )
      )
      |> MapSet.new()

    actor = Repo.get(Accounts.Model.User, job.actor_id)
    community = Repo.get(Community, job.community_id)

    destinations =
      for row <- rows,
          {target, slug} <- List.wrap(targets[row["targetKey"]]),
          slug = slug || target.new_collection_spec["slug"],
          is_binary(slug),
          authorized?(row, target, actor, community, articles, nodes),
          into: %{} do
        query = URI.encode_query([{"collection", slug}, {"node", row["plannedNodeId"]}], :rfc3986)
        href = "/#{URI.encode(community.slug, &URI.char_unreserved?/1)}/doc?" <> query
        {row, Map.put(Map.take(row, ~w(contentKey sourceCollectionKey nodeKey)), "href", href)}
      end

    # 在完整候选集中判定唯一性。失去授权的本地位置不能触发跨集合回退。
    pairs = Enum.map(rows, &{&1, destinations[&1]})

    by_node =
      Enum.group_by(pairs, fn {row, _} -> {row["sourceCollectionKey"], row["nodeKey"]} end)

    by_content = Enum.group_by(pairs, fn {row, _} -> row["contentKey"] end)
    Map.merge(by_node, by_content)
  end

  defp add_completed(targets, [], _), do: targets

  defp add_completed(targets, completed, community_id) do
    collections = Enum.map(completed, & &1.collection_id)

    slugs =
      Repo.all(
        from(c in DocsCollection,
          where:
            c.id in ^collections and c.community_id == ^community_id and is_nil(c.archived_at),
          select: {c.id, c.slug}
        )
      )
      |> Map.new()

    Enum.reduce(completed, targets, fn target, acc ->
      case slugs[target.collection_id] do
        nil -> acc
        slug -> Map.put(acc, target.target_key, {target, slug})
      end
    end)
  end

  defp authorized?(%{"articleId" => nil, "treeNodeId" => nil}, target, actor, community, _, _) do
    if is_nil(target.collection_id) do
      match?(
        {:ok, _},
        CMS.Gate.check_community_workflow_in_transaction(actor, :docs_queue_configure, community)
      )
    else
      true
    end
  end

  defp authorized?(row, target, actor, community, articles, nodes) do
    id = row["articleId"]
    site = %{community | docs_collection_id: target.collection_id}

    MapSet.member?(nodes, {target.collection_id, row["treeNodeId"], id}) and
      not is_nil(articles[id]) and
      match?({:ok, _}, CMS.Gate.Access.Check.article(actor, :read_draft, articles[id], site))
  end
end
