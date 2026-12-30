defmodule GroupherServer.CMS.Import.Mappings do
  @moduledoc """
  在调用方的单元事务内写入集合、导航与正文映射。保留决定独立于成功基线。

      锁定当前单元映射 -> 核对冻结事实 -> 分别推进导航和正文基线
  """

  require Logger
  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Import.{Bindings, Datasets, MappingReviews, Plans, Targets}

  alias CMS.Import.Model.{
    CollectionMapping,
    ContentMapping,
    Job,
    NavigationMapping,
    RetainedDecision
  }

  alias CMS.Model.{
    ArticleBody,
    ArticlePublicBody,
    ArticleWorkingCopy,
    Community,
    DocsCollection,
    DocsTreeNode
  }

  @baseline ~w(sourceRevision sourceDigest localDigest normalizedContentDigest contentVersionRef navigationDigest codecVersion assetDigests baseRef)

  def lock_unit(%Job{} = job, targets, operations) do
    keys = MapSet.new(operations, &position/1)

    selected =
      for target <- targets, is_nil(target.new_collection_spec) do
        %{
          "targetKey" => target.target_key,
          "existingCollectionId" => target.collection_id,
          "sourceCollectionKeys" => target.source_collection_keys
        }
      end

    ids = Enum.map(selected, & &1["existingCollectionId"])

    with true <- Repo.in_transaction?(),
         %GroupherServer.Accounts.Model.User{} = actor <-
           Repo.get(GroupherServer.Accounts.Model.User, job.actor_id),
         {:ok, {snapshot, _}} <- Plans.snapshot(job),
         {:ok, :pass} <- MappingReviews.verify(job, ids),
         {:ok, :pass} <- lock_mappings(job, ids),
         {:ok, live} <-
           Bindings.read(
             job,
             %Community{id: job.community_id},
             actor,
             reference_targets(job, snapshot["plan"])
           ) do
      previous = index(snapshot["bindings"], keys)
      current = index(live, keys)

      if previous == current do
        Logger.info("doc_import_apply stage=mapping_snapshot outcome=complete")
        {:ok, current}
      else
        fields = changed_fields(previous, current)
        Logger.warning("doc_import_apply stage=mapping_snapshot outcome=changed fields=#{fields}")
        {:error, :import_intent_conflict}
      end
    else
      false -> {:error, :transaction_required}
      nil -> {:error, :import_forbidden}
      {:error, _} = error -> error
    end
  end

  # 跨集合地址的反解范围与冻结一致。仅锁定并比较本单元实际操作。
  def reference_targets(job, plan) do
    keys = MapSet.new(plan["targets"], & &1["targetKey"])

    previous =
      for target <- Targets.completed(job), not MapSet.member?(keys, target.target_key) do
        Targets.external(target)
      end

    plan["targets"] ++ previous
  end

  defp changed_fields(previous, current) do
    fields =
      ~w(articleId treeNodeId mappingId navigationMappingId mappingRevision base audienceDigest retained)

    changes =
      for {key, row} <- previous, field <- fields, row[field] != current[key][field], do: field

    local =
      for {key, row} <- previous,
          field <-
            ~w(localDigest normalizedContentDigest navigationDigest assetDigests contentVersionRef publicSnapshotId title unresolvedReference),
          row["local"][field] != current[key]["local"][field],
          do: "local." <> field

    changes = changes ++ local

    changes =
      if MapSet.new(Map.keys(previous)) == MapSet.new(Map.keys(current)) do
        changes
      else
        ["positions" | changes]
      end

    changes |> Enum.uniq() |> Enum.sort() |> Enum.join(",")
  end

  defp position(row), do: {row["targetKey"], row["sourceCollectionKey"], row["nodeKey"]}

  defp index(bindings, keys) do
    for item <- bindings, MapSet.member?(keys, position(item)), into: %{} do
      {position(item), item}
    end
  end

  defp lock_mappings(job, ids) do
    scope = fn model ->
      Repo.all(
        from(m in model,
          where:
            m.community_id == ^job.community_id and m.connection_id == ^job.connection_id and
              m.collection_id in ^ids,
          order_by: m.id,
          lock: "FOR UPDATE",
          select: m.id
        )
      )
    end

    collections = scope.(CollectionMapping)
    contents = scope.(ContentMapping)

    Repo.all(
      from(m in NavigationMapping,
        where: m.collection_mapping_id in ^collections,
        order_by: m.id,
        lock: "FOR UPDATE",
        select: m.id
      )
    )

    Repo.all(
      from(d in RetainedDecision,
        where: d.content_mapping_id in ^contents,
        order_by: d.id,
        lock: "FOR UPDATE",
        select: d.id
      )
    )

    Logger.info("doc_import_apply stage=mapping_locks outcome=complete")
    {:ok, :pass}
  end

  def commit(%Job{} = job, rows) when is_list(rows) do
    with true <- Repo.in_transaction?(),
         {:ok, rows} <- hydrate(job, rows),
         true <- Enum.all?(rows, &valid_row?/1),
         {:ok, :pass} <-
           MappingReviews.verify(
             job,
             Enum.uniq_by(rows, & &1.collection_id) |> Enum.map(& &1.collection_id)
           ),
         {:ok, :pass} <- verify_targets(job, rows),
         {:ok, collections} <- collections(job, rows),
         {:ok, baselines} <- navigation_baselines(job),
         {:ok, :pass} <- save_nodes(rows, collections, baselines),
         {:ok, :pass} <- save_contents(job, rows) do
      {:ok, :pass}
    else
      false -> {:error, :invalid_import_unit}
      error -> error
    end
  end

  defp hydrate(job, rows) do
    ids = for %{node_type: "page", article_id: id} <- rows, do: id

    drafts =
      Repo.all(
        from(w in ArticleWorkingCopy,
          join: b in ArticleBody,
          on: b.id == w.body_id,
          where: w.article_id in ^ids and w.scope_type == :default and w.scope_id == w.article_id,
          select: {w.article_id, w.id, w.revision, b.json}
        )
      )
      |> Map.new(fn {id, copy, revision, json} -> {id, {"#{copy}:#{revision}", json}} end)

    missing = Enum.uniq(ids) -- Map.keys(drafts)

    public =
      Repo.all(
        from(b in ArticlePublicBody,
          where: b.article_id in ^missing,
          select: {b.article_id, b.snapshot_id, b.json}
        )
      )
      |> Map.new(fn {id, ref, json} -> {id, {ref, json}} end)

    local = Map.merge(public, drafts)

    updated =
      Enum.map(rows, fn row ->
        if row.node_type == "page" and row.content_decision not in ~w(keepLocal skip) do
          baseline =
            row.baseline
            |> Map.update!("baseRef", &"#{job.dataset_ref}:#{&1}")
            |> Map.put("datasetDigest", job.dataset_digest)

          case local[row.article_id] do
            nil ->
              %{row | baseline: baseline}

            {ref, json} ->
              facts = %{"localDigest" => Datasets.digest(json), "contentVersionRef" => ref}
              %{row | baseline: Map.merge(baseline, facts)}
          end
        else
          row
        end
      end)

    {:ok, updated}
  end

  defp valid_row?(%{
         collection_id: id,
         source_collection_key: source,
         node_key: key,
         node_type: type,
         tree_node_id: node,
         content_key: content,
         article_id: article,
         baseline: baseline,
         content_decision: body,
         navigation_decision: navigation
       }) do
    is_binary(id) and Ecto.UUID.cast(id) == {:ok, id} and
      Enum.all?([source, key, node], &label?/1) and type in ~w(page tab group link pin) and
      navigation in ~w(create update advanceBaseline keepLocal skip) and
      is_map(baseline) and label?(baseline["navigationDigest"]) and
      if type == "page" do
        body in ~w(create update reuse advanceBaseline keepLocal skip) and
          label?(content) and is_binary(article) and Ecto.UUID.cast(article) == {:ok, article} and
          Enum.all?(@baseline, &Map.has_key?(baseline, &1)) and
          Enum.all?(@baseline -- ["assetDigests"], &label?(baseline[&1])) and
          is_map(baseline["assetDigests"])
      else
        is_nil(content) and is_nil(article)
      end
  end

  defp valid_row?(_), do: false

  defp label?(value) do
    is_binary(value) and byte_size(value) in 1..255 and String.valid?(value) and
      not String.contains?(value, <<0>>)
  end

  defp verify_targets(job, rows) do
    ids = Enum.uniq_by(rows, & &1.collection_id) |> Enum.map(& &1.collection_id)
    nodes = Enum.map(rows, & &1.tree_node_id)

    actual =
      Repo.all(
        from(t in DocsTreeNode,
          join: c in DocsCollection,
          on: c.id == t.collection_id and c.community_id == t.community_id,
          where:
            t.community_id == ^job.community_id and t.collection_id in ^ids and
              t.node_id in ^nodes and t.stage == :draft and is_nil(c.archived_at),
          select: {t.collection_id, t.node_id, t.type, t.doc_id}
        )
      )
      |> MapSet.new(fn {id, node, type, doc} -> {id, node, Atom.to_string(type), doc} end)

    valid =
      Enum.all?(rows, fn row ->
        MapSet.member?(
          actual,
          {row.collection_id, row.tree_node_id, row.node_type, row.article_id}
        )
      end)

    if valid, do: {:ok, :pass}, else: {:error, :invalid_import_unit}
  end

  defp collections(job, rows) do
    keys = Enum.uniq(Enum.map(rows, &{&1.collection_id, &1.source_collection_key}))
    now = DateTime.utc_now(:second)

    attrs =
      for {id, key} <- keys do
        %{
          community_id: job.community_id,
          connection_id: job.connection_id,
          collection_id: id,
          source_collection_key: key,
          inserted_at: now,
          updated_at: now
        }
      end

    Repo.insert_all(CollectionMapping, attrs,
      on_conflict: :nothing,
      conflict_target: [:community_id, :connection_id, :source_collection_key, :collection_id]
    )

    ids = Enum.map(keys, &elem(&1, 0))

    mappings =
      Repo.all(
        from(m in CollectionMapping,
          where:
            m.community_id == ^job.community_id and m.connection_id == ^job.connection_id and
              m.collection_id in ^ids,
          order_by: m.id,
          lock: "FOR UPDATE"
        )
      )

    {:ok, Map.new(mappings, &{{&1.collection_id, &1.source_collection_key}, &1.id})}
  end

  defp navigation_baselines(%Job{plan_revision: 0}), do: {:ok, %{}}

  defp navigation_baselines(job) do
    with {:ok, {plan, _}} <- Plans.frozen(job),
         {:ok, {dataset, _}} <- Datasets.read(job) do
      collections = Map.new(dataset["collections"], &{&1["sourceCollectionKey"], &1})

      actions =
        Map.new(plan["decisions"], &{CMS.Import.Planning.Input.decision_key(&1), &1["action"]})

      facts = %{
        collections: collections,
        targets: plan["targets"],
        actions: actions,
        bindings: %{}
      }

      with {:ok, nodes} <- CMS.Import.Planning.Navigation.collect(facts) do
        {:ok, Map.new(nodes, &{{&1.collection, &1.key, &1.digest}, &1.baseline})}
      end
    end
  end

  defp save_nodes(rows, collections, baselines) do
    now = DateTime.utc_now(:second)

    attrs =
      Enum.map(rows, fn row ->
        id = Map.fetch!(collections, {row.collection_id, row.source_collection_key})

        %{
          collection_mapping_id: id,
          node_key: row.node_key,
          node_type: row.node_type,
          tree_node_id: row.tree_node_id,
          content_key: row.content_key,
          navigation_digest: row.baseline["navigationDigest"],
          retained: nil,
          navigation_baseline:
            baselines[{row.source_collection_key, row.node_key, row.baseline["navigationDigest"]}],
          inserted_at: now,
          updated_at: now
        }
      end)

    identities = Enum.map(attrs, &{&1.collection_mapping_id, &1.node_key})
    ids = Enum.map(identities, &elem(&1, 0))
    previous = Repo.all(from(m in NavigationMapping, where: m.collection_mapping_id in ^ids))

    bindings =
      Map.new(
        previous,
        &{{&1.collection_mapping_id, &1.node_key},
         {&1.tree_node_id, &1.node_type, &1.content_key}}
      )

    valid =
      Enum.all?(attrs, fn row ->
        value = {row.tree_node_id, row.node_type, row.content_key}
        Map.get(bindings, {row.collection_mapping_id, row.node_key}, value) == value
      end)

    if valid and length(identities) == length(Enum.uniq(identities)) do
      changes =
        for {row, attr} <- Enum.zip(rows, attrs),
            row.navigation_decision not in ~w(keepLocal skip),
            do: attr

      Repo.insert_all(NavigationMapping, changes,
        conflict_target: [:collection_mapping_id, :node_key],
        on_conflict:
          {:replace, [:navigation_digest, :navigation_baseline, :retained, :updated_at]}
      )

      {:ok, :pass}
    else
      {:error, :import_intent_conflict}
    end
  end

  defp save_contents(job, rows) do
    pages = Enum.filter(rows, &(&1.node_type == "page"))
    ids = Enum.map(pages, & &1.collection_id)

    existing =
      Repo.all(
        from(m in ContentMapping,
          where:
            m.community_id == ^job.community_id and m.connection_id == ^job.connection_id and
              m.collection_id in ^ids,
          order_by: m.id,
          lock: "FOR UPDATE"
        )
      )

    by_key = Map.new(existing, &{{&1.collection_id, &1.content_key}, &1})
    keys = Enum.map(pages, &{&1.collection_id, &1.content_key})

    if length(keys) == length(Enum.uniq(keys)) do
      Enum.reduce_while(pages, {:ok, :pass}, fn row, _ ->
        case save_content(job, row, by_key[{row.collection_id, row.content_key}]) do
          {:ok, _} -> {:cont, {:ok, :pass}}
          error -> {:halt, error}
        end
      end)
    else
      {:error, :import_intent_conflict}
    end
  end

  defp save_content(_, %{content_decision: decision}, nil) when decision in ~w(keepLocal skip) do
    {:error, :import_intent_conflict}
  end

  defp save_content(job, row, nil) do
    Repo.insert(%ContentMapping{
      community_id: job.community_id,
      connection_id: job.connection_id,
      collection_id: row.collection_id,
      content_key: row.content_key,
      article_id: row.article_id,
      baseline: row.baseline,
      revision: 1
    })
  end

  defp save_content(_, row, mapping) when row.article_id != mapping.article_id do
    {:error, :import_intent_conflict}
  end

  defp save_content(_, row, mapping) do
    baseline =
      if row.content_decision in ~w(keepLocal skip) do
        mapping.baseline
      else
        row.baseline
      end

    navigation =
      if row.navigation_decision in ~w(keepLocal skip) do
        mapping.baseline["navigationDigest"]
      else
        row.baseline["navigationDigest"]
      end

    baseline = Map.put(baseline, "navigationDigest", navigation)

    # 导航回到原基线时摘要可能相同，旧保留凭据仍须失效。保留中的维度在提交后重建。
    Repo.delete_all(from(d in RetainedDecision, where: d.content_mapping_id == ^mapping.id))

    if baseline == mapping.baseline do
      {:ok, mapping}
    else
      Repo.update(
        Ecto.Changeset.change(mapping, baseline: baseline, revision: mapping.revision + 1)
      )
    end
  end

  def retain_unit(job, unit, plan, targets) do
    retained =
      for row <- plan["operations"],
          row["targetKey"] in unit["targetKeys"],
          is_map(row["retained"]),
          do: row

    case retained do
      [] ->
        {:ok, :pass}

      rows ->
        with {:ok, bindings} <- Bindings.after_commit(job, targets) do
          save_retained(job, rows, bindings)
        end
    end
  end

  defp save_retained(job, rows, bindings) do
    Enum.reduce_while(rows, {:ok, :pass}, fn row, _ ->
      binding = bindings[position(row)]
      previous = row["retained"]["binding"]

      with true <-
             is_map(binding) and binding["treeNodeId"] == row["plannedNodeId"] and
               binding["treeNodeId"] == previous["treeNodeId"] and
               binding["contentKey"] == previous["contentKey"] and is_map(binding["local"]),
           fingerprint = Map.put(row["retained"], "binding", binding),
           {:ok, _} <- save_retained_mapping(job, previous, binding, fingerprint) do
        {:cont, {:ok, :pass}}
      else
        {:error, _} = error -> {:halt, error}
        _ -> {:halt, {:error, :import_intent_conflict}}
      end
    end)
  end

  defp save_retained_mapping(job, %{"contentKey" => nil} = previous, binding, fingerprint) do
    id = previous["navigationMappingId"]

    with true <- is_integer(id) and binding["navigationMappingId"] == id,
         %NavigationMapping{} = mapping <-
           Repo.one(
             from(n in NavigationMapping,
               join: c in CollectionMapping,
               on: n.collection_mapping_id == c.id,
               where:
                 c.community_id == ^job.community_id and c.connection_id == ^job.connection_id and
                   c.source_collection_key == ^binding["sourceCollectionKey"] and
                   n.id == ^id and n.node_key == ^binding["nodeKey"] and
                   n.tree_node_id == ^binding["treeNodeId"] and is_nil(n.content_key),
               select: n
             )
           ) do
      Repo.update(Ecto.Changeset.change(mapping, retained: fingerprint))
    else
      _ -> {:error, :import_intent_conflict}
    end
  end

  defp save_retained_mapping(job, previous, binding, fingerprint) do
    id = previous["mappingId"]

    with true <-
           is_integer(id) and binding["mappingId"] == id and
             binding["articleId"] == previous["articleId"],
         %ContentMapping{} = mapping <-
           Repo.get_by(ContentMapping,
             id: id,
             community_id: job.community_id,
             connection_id: job.connection_id
           ) do
      retain(mapping, fingerprint)
    else
      _ -> {:error, :import_intent_conflict}
    end
  end

  def retain(mapping, fingerprint) when is_map(fingerprint) do
    attrs = %RetainedDecision{content_mapping_id: mapping.id, fingerprint: fingerprint}

    Repo.insert(attrs,
      conflict_target: [:content_mapping_id],
      on_conflict: {:replace, [:fingerprint, :updated_at]}
    )
  end
end
