defmodule GroupherServer.CMS.DocTree.Workflows.Import.Materialize do
  @moduledoc """
  将冻结的操作和锁后读取的事实拼成写入单元。先分配共享身份，再组装目标草稿树。

      冻结操作与暂存正文 -> 分配共享文章身份 -> 组装目标草稿树 -> 交给 UnitWriter
  """
  require Logger

  import GroupherServer.CMS.DocTree.Workflows.Import.References, only: [node_id: 1]

  alias GroupherServer.CMS
  alias CMS.DocTree.Workflows.Import.References
  alias CMS.Import.Planning.Navigation

  @types %{"tab" => :tab, "group" => :group, "page" => :page, "link" => :link}
  @fields ~w(node_id type parent_node_id index title href doc_id marker badge hidden unlisted)a

  def build(dataset, operations, trees, states, bindings, bodies, external \\ []) do
    skipped =
      for row <- operations,
          row["decision"] == "skip",
          row["pinSkipped"] == true,
          row["nodeType"] == "page",
          into: MapSet.new() do
        position(row)
      end

    operations = Enum.reject(operations, &(&1["decision"] == "skip"))
    contents = Map.new(dataset["contents"], &{&1["contentKey"], &1})
    sources = Map.new(dataset["collections"], &{&1["sourceCollectionKey"], &1})
    writes = Enum.filter(operations, &(&1["contentDecision"] in ~w(create update)))
    required = MapSet.new(writes, & &1["contentKey"])

    references =
      References.index(operations ++ external, trees)
      |> Map.put(:external_keys, MapSet.new(external, & &1["targetKey"]))
      |> Map.put(:skipped, skipped)

    with true <- required == MapSet.new(Map.keys(bodies)),
         {:ok, identities} <- article_ids(operations),
         {:ok, :pass} <- verify_bindings(operations, bindings),
         {:ok, prepared} <-
           prepare_contents(
             writes,
             identities,
             references,
             states,
             contents,
             bodies,
             dataset["source"]["platform"]
           ),
         {:ok, targets, mappings} <-
           prepare_trees(operations, references, sources, identities, dataset, contents, bindings) do
      {:ok, %{targets: targets, contents: prepared, mappings: mappings}}
    else
      false -> {:error, :import_intent_conflict}
      {:error, _} = error -> error
    end
  end

  defp position(row), do: {row["targetKey"], row["sourceCollectionKey"], row["nodeKey"]}

  defp article_ids(operations) do
    operations
    |> Enum.filter(&(&1["nodeType"] == "page"))
    |> Enum.group_by(& &1["contentIdentity"])
    |> Enum.reduce_while({:ok, %{}}, fn {identity, rows}, {:ok, ids} ->
      case Enum.uniq_by(rows, & &1["plannedArticleId"]) do
        [%{"plannedArticleId" => id}] when is_binary(identity) and is_binary(id) ->
          if Ecto.UUID.cast(id) == {:ok, id} do
            {:cont, {:ok, Map.put(ids, identity, id)}}
          else
            {:halt, {:error, :import_intent_conflict}}
          end

        _ ->
          {:halt, {:error, :import_intent_conflict}}
      end
    end)
  end

  defp verify_bindings(operations, bindings) do
    valid =
      Enum.all?(operations, fn row ->
        key = position(row)
        binding = bindings[key]

        is_binary(row["plannedNodeId"]) and
          (is_nil(row["treeNodeId"]) or row["treeNodeId"] == row["plannedNodeId"]) and
          (is_nil(row["articleId"]) or row["articleId"] == row["plannedArticleId"]) and
          binding["treeNodeId"] == row["treeNodeId"] and
          binding["articleId"] == row["articleId"] and
          (is_nil(binding) or binding["authorized"] == true)
      end)

    if valid, do: {:ok, :pass}, else: {:error, :import_intent_conflict}
  end

  defp prepare_contents(writes, ids, references, states, contents, bodies, platform) do
    Enum.reduce_while(writes, {:ok, []}, fn row, {:ok, acc} ->
      key = row["contentKey"]
      id = ids[row["contentIdentity"]]
      source = contents[key]

      with %{"title" => title, "assetKeys" => assets, "links" => links} <- source,
           {:ok, :pass} <- verify_body(links, bodies[key], row["sourceCollectionKey"], references),
           true <- is_list(assets),
           true <- is_binary(title) and is_map(bodies[key]),
           true <- row["contentDecision"] == "create" == is_nil(states[id]) do
        # 原生包的首个页面标题只用于初次建文。已有文章继续沿用自己的标题。
        attrs = %{body_bag: bodies[key]}

        attrs =
          if platform == "github" or is_nil(states[id]),
            do: Map.put(attrs, :title, title),
            else: attrs

        item = %{
          community: references.trees[row["targetKey"]].community,
          target_key: row["targetKey"],
          content_key: key,
          asset_keys: assets,
          article_id: id,
          state: states[id],
          attrs: attrs
        }

        {:cont, {:ok, [item | acc]}}
      else
        _ -> {:halt, {:error, :invalid_import_unit}}
      end
    end)
  end

  defp verify_body(links, body, source, references) do
    case References.verify_body(links, body, source, references) do
      {:ok, :pass} = result ->
        result

      {:error, _} = error ->
        Logger.warning(
          "docs_import_commit stage=body_references outcome=denied reason=reference_mismatch"
        )

        error
    end
  end

  defp prepare_trees(operations, references, sources, identities, dataset, contents, bindings) do
    by_target = Enum.group_by(operations, & &1["targetKey"])

    references.trees
    |> Map.drop(MapSet.to_list(references.external_keys))
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.reduce_while({:ok, [], []}, fn {key, tree}, {:ok, targets, mappings} ->
      rows = Map.get(by_target, key, [])
      collection_id = tree.community.docs_collection_id

      with {:ok, nodes} <- nodes(tree.rows, rows, sources, identities, references),
           {:ok, mapped} <- mappings(rows, collection_id, identities, dataset, contents, bindings) do
        {:cont, {:ok, [Map.put(tree, :nodes, nodes) | targets], mapped ++ mappings}}
      else
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp nodes(existing, rows, sources, identities, references) do
    draft = Map.new(existing, &{&1.node_id, Map.take(&1, @fields)})
    by_source = Enum.group_by(rows, & &1["sourceCollectionKey"])

    by_source
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.reduce_while({:ok, draft}, fn {key, operations}, {:ok, nodes} ->
      source = sources[key]
      index = Map.new(operations, &{&1["nodeKey"], &1})
      inputs = flatten(source["tabs"], nil)

      target = hd(operations)["targetKey"]

      pins =
        Enum.reject(
          source["pins"],
          &MapSet.member?(references.skipped, {target, key, &1["nodeKey"]})
        )

      with true <- Enum.all?(operations, &matches_order?(&1, inputs)),
           {:ok, updated} <- merge_nodes(nodes, index, inputs, identities, references),
           {:ok, pinned} <- pins(updated, pins, index, inputs, references) do
        {:cont, {:ok, pinned}}
      else
        false -> {:halt, {:error, :invalid_import_unit}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, target} -> {:ok, ordered_nodes(target)}
      error -> error
    end
  end

  defp flatten(nodes, parent) do
    nodes
    |> Navigation.ordered()
    |> Enum.with_index()
    |> Enum.reduce(%{}, fn {node, index}, acc ->
      key = node["nodeKey"]
      children = node["groups"] || node["pages"] || []
      acc |> Map.put(key, {node, parent, index}) |> Map.merge(flatten(children, key))
    end)
  end

  defp merge_nodes(draft, index, inputs, identities, references) do
    index
    |> Enum.sort_by(fn {key, _} -> source_order(inputs, key) end)
    |> Enum.reduce_while({:ok, draft}, fn {key, row}, {:ok, nodes} ->
      {node, parent, _index} = inputs[key]
      id = node_id(row)
      parent_id = if parent, do: node_id(index[parent])
      type = @types[row["nodeType"]]
      doc_id = identities[row["contentIdentity"]]
      old = nodes[id]

      cond do
        is_nil(type) or (not is_nil(parent) and is_nil(parent_id)) ->
          {:halt, {:error, :invalid_import_unit}}

        row["navigationDecision"] == "create" and not is_nil(old) ->
          {:halt, {:error, :import_intent_conflict}}

        row["navigationDecision"] != "create" and
            (is_nil(old) or old.type != type or old.doc_id != doc_id) ->
          {:halt, {:error, :import_intent_conflict}}

        row["navigationDecision"] in ~w(create update) ->
          position = row["index"]

          updated = %{
            node_id: id,
            parent_node_id: parent_id,
            type: type,
            doc_id: doc_id,
            title: node["title"],
            index: position,
            href: nil,
            marker: old && old.marker,
            badge: old && old.badge,
            hidden: node["hidden"] == true,
            unlisted: type == :page and node["unlisted"] == true
          }

          case link_href(type, node, row["sourceCollectionKey"], references) do
            {:ok, href} -> {:cont, {:ok, Map.put(nodes, id, %{updated | href: href})}}
            {:error, _} = error -> {:halt, error}
          end

        true ->
          {:cont, {:ok, nodes}}
      end
    end)
  end

  defp link_href(:link, %{"target" => target} = node, source, references) when is_map(target) do
    with false <- Map.has_key?(target, "anchor"),
         {:ok, href} <- References.resolve(target, source, references) do
      References.with_anchor(href, node["anchor"])
    else
      true -> {:error, :import_intent_conflict}
      {:error, _} = error -> error
    end
  end

  defp link_href(:link, _, _, _), do: {:error, :import_intent_conflict}
  defp link_href(_, _, _, _), do: {:ok, nil}

  defp pins(nodes, pins, index, inputs, references) do
    existing_pins =
      nodes
      |> Map.values()
      |> Enum.filter(&(&1.type == :pin))
      |> Enum.group_by(&{&1.parent_node_id, &1.href})

    pins
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, nodes}, fn {pin, position}, {:ok, acc} ->
      key = pin["nodeKey"]
      row = index[key]

      with %{"nodeType" => "page"} <- row,
           {:ok, href} <- References.href(row, references),
           {:ok, tab} <- tab_for(key, inputs),
           parent = node_id(index[tab]),
           %{type: :tab} <- acc[parent],
           {:ok, id} <- pin_identity(existing_pins, parent, href, row) do
        existing = acc[id]
        page = acc[node_id(row)]

        target = %{
          node_id: id,
          type: :pin,
          parent_node_id: parent,
          index: position,
          title: page.title,
          href: href,
          doc_id: nil,
          marker: nil,
          badge: nil,
          hidden: page.hidden,
          unlisted: false
        }

        cond do
          existing &&
              (existing.type != :pin or existing.href != href or existing.parent_node_id != parent) ->
            {:halt, {:error, :import_intent_conflict}}

          row["navigationDecision"] in ~w(create update) ->
            {:cont, {:ok, Map.put(acc, id, target)}}

          row["navigationDecision"] == "keepLocal" or not is_nil(existing) ->
            {:cont, {:ok, acc}}

          true ->
            {:halt, {:error, :import_intent_conflict}}
        end
      else
        _ -> {:halt, {:error, :import_intent_conflict}}
      end
    end)
  end

  # 已持久化的 Pin 以所属 Tab 和页面稳定地址识别，保留原逻辑 ID。
  defp pin_identity(pins, parent, href, row) do
    case Map.get(pins, {parent, href}, []) do
      [] -> {:ok, References.pin_id(row)}
      [pin] -> {:ok, pin.node_id}
      _ -> {:error, :import_intent_conflict}
    end
  end

  defp tab_for(key, inputs) do
    case inputs[key] do
      {_, nil, _} -> {:ok, key}
      {_, parent, _} -> tab_for(parent, inputs)
      nil -> {:error, :import_intent_conflict}
    end
  end

  defp matches_order?(row, inputs) do
    case inputs[row["nodeKey"]] do
      {node, parent, index} ->
        children = node["groups"] || node["pages"] || []

        Map.has_key?(row, "parentKey") and row["parentKey"] == parent and row["index"] == index and
          row["orderNormalized"] == (children != Navigation.ordered(children))

      nil ->
        false
    end
  end

  defp source_order(inputs, key) do
    {_, parent, index} = inputs[key]
    {parent || "", index}
  end

  # 新组插入已有页面之前时，按完整同级序列重排，Pin 使用自己的独立序列。
  defp ordered_nodes(nodes) do
    nodes
    |> Map.values()
    |> Enum.group_by(&{&1.parent_node_id, &1.type == :pin})
    |> Enum.flat_map(fn {_, siblings} ->
      siblings
      |> Enum.sort_by(& &1.index)
      |> Enum.map(&%{"type" => Atom.to_string(&1.type), "node" => &1})
      |> Navigation.ordered()
      |> Enum.with_index(fn %{"node" => node}, index -> %{node | index: index} end)
    end)
  end

  defp mappings(rows, collection_id, identities, dataset, contents, bindings) do
    assets = Map.new(dataset["assets"], &{&1["assetKey"], &1["digest"]})

    mapped =
      for row <- rows,
          row["contentDecision"] in ~w(create update advanceBaseline reuse) or
            row["navigationDecision"] in ~w(create update advanceBaseline) do
        key = position(row)
        source = contents[row["contentKey"]]
        local = bindings[key]["local"]
        digest = row["normalizedContentDigest"]

        baseline = %{
          "sourceRevision" => dataset["source"]["revision"],
          "sourceDigest" => source["sourceDigest"],
          "sourceTitle" => if(dataset["source"]["platform"] == "github", do: source["title"]),
          "localDigest" => local["localDigest"],
          "normalizedContentDigest" => digest,
          "contentVersionRef" => local["contentVersionRef"],
          "navigationDigest" => row["navigationDigest"],
          "codecVersion" => dataset["codecVersion"],
          "assetDigests" => Map.take(assets, source["assetKeys"] || []),
          "baseRef" => source["bodyRef"]
        }

        previous = bindings[key]["base"]

        baseline =
          cond do
            row["contentDecision"] in ~w(keepLocal skip) ->
              Map.put(previous, "navigationDigest", row["navigationDigest"])

            row["navigationDecision"] in ~w(keepLocal skip) ->
              Map.put(baseline, "navigationDigest", previous["navigationDigest"])

            true ->
              baseline
          end

        %{
          content_decision: row["contentDecision"],
          navigation_decision: row["navigationDecision"],
          collection_id: collection_id,
          source_collection_key: row["sourceCollectionKey"],
          node_key: row["nodeKey"],
          node_type: row["nodeType"],
          tree_node_id: node_id(row),
          content_key: row["contentKey"],
          article_id: identities[row["contentIdentity"]],
          baseline: baseline
        }
      end

    {:ok, mapped}
  end
end
