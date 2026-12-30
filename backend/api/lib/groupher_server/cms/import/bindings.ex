defmodule GroupherServer.CMS.Import.Bindings do
  @moduledoc """
  从社区内已绑定对象恢复三方比较事实，默认副本优先于当前公开快照。

      集合映射 -> 文章权限与受众 -> 基线和本地正文、导航事实
  """

  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Gate.Context.Scope
  alias CMS.Import.{Datasets, DocAssets.Resource, Planning.Navigation}
  alias CMS.Model.CommunityAsset

  alias CMS.Import.Model.{
    CollectionMapping,
    ContentMapping,
    Job,
    NavigationMapping,
    RetainedDecision
  }

  alias CMS.Model.{
    Article,
    ArticleBody,
    ArticlePublic,
    ArticlePublicBody,
    ArticleWorkingCopy,
    Community,
    DocsCollection,
    DocsTrashedTreeNode,
    DocsTreeNode
  }

  @doc "在提交事务内按实际写入后的映射、正文和导航重建保留凭据所需的事实。"
  def after_commit(job, targets) do
    with true <- Repo.in_transaction?(),
         %GroupherServer.Accounts.Model.User{} = actor <-
           Repo.get(GroupherServer.Accounts.Model.User, job.actor_id),
         %Community{} = community <- Repo.get(Community, job.community_id),
         {:ok, rows} <-
           read(job, community, actor, Enum.map(targets, &CMS.Import.Targets.external/1)) do
      indexed =
        Map.new(rows, fn row ->
          key = {row["targetKey"], row["sourceCollectionKey"], row["nodeKey"]}
          {key, Map.delete(row, "retained")}
        end)

      {:ok, indexed}
    else
      false -> {:error, :transaction_required}
      nil -> {:error, :import_forbidden}
      {:error, _} = error -> error
    end
  end

  @doc "只读取来源版本所需的映射事实。批量 Gate 拒绝不会回滚整个来源列表。"
  def source_facts(job, community, actor, ids) do
    rows = rows(job, ids)
    articles = Enum.filter(rows, & &1.article_id)
    article_ids = Enum.uniq(Enum.map(articles, & &1.article_id))

    with {:ok, :pass} <- check_trash(job, rows),
         {:ok, :pass} <- CMS.Articles.MutationLock.admit(article_ids, [community.id], :shared),
         {:ok, :pass} <- CMS.Articles.MutationLock.lock_article_rows(article_ids),
         {:ok, :pass} <- authorize_source(articles, community, actor) do
      facts =
        Enum.map(rows, fn row ->
          base =
            Map.put(
              row.baseline || %{"codecVersion" => "plate-v1"},
              "navigationDigest",
              row.navigation_digest
            )

          %{
            "mappingId" => row.mapping_id,
            "revision" => row.revision,
            "treeNodeId" => row.tree_node_id,
            "base" => base
          }
        end)

      {:ok, facts}
    end
  end

  defp authorize_source(rows, community, actor) do
    rows
    |> Enum.group_by(& &1.collection, & &1.article_id)
    |> Enum.reduce_while({:ok, :pass}, fn {collection, ids}, _ ->
      site = %{community | docs_collection_id: collection}

      with {:ok, :pass} <-
             CMS.Gate.Access.Check.authorize_docs_in_transaction(actor, :read_draft, site, ids),
           {:ok, :pass} <-
             CMS.Gate.Access.Check.authorize_docs_in_transaction(actor, :edit, site, ids) do
        {:cont, {:ok, :pass}}
      else
        {:error, %CMS.Gate.Decision{primary: %{reason: :permission_denied}}} ->
          {:halt, {:error, :import_forbidden}}

        {:error, _} = error ->
          {:halt, error}
      end
    end)
  end

  def read(job, community, actor, targets) do
    selected = Map.new(targets, &{&1["existingCollectionId"], &1})
    ids = Map.keys(selected) -- [nil]
    rows = rows(job, ids)
    article_ids = rows |> Enum.map(& &1.article_id) |> Enum.reject(&is_nil/1) |> Enum.uniq()
    articles = Repo.all(from(a in Article, where: a.id in ^article_ids and a.thread == :doc))
    by_article = Map.new(articles, &{&1.id, &1})

    with {:ok, :pass} <- check_trash(job, rows),
         {:ok, :pass} <- authorize(rows, by_article, actor, community),
         {:ok, audience} <- audience(article_ids, actor) do
      {:ok, project(rows, selected, ids, article_ids, audience, community, job)}
    end
  end

  defp rows(_, []), do: []

  defp rows(job, ids) do
    Repo.all(
      from(c in CollectionMapping,
        join: n in NavigationMapping,
        on: n.collection_mapping_id == c.id,
        left_join: b in ContentMapping,
        on:
          b.community_id == c.community_id and b.collection_id == c.collection_id and
            b.connection_id == c.connection_id and b.content_key == n.content_key,
        left_join: d in RetainedDecision,
        on: d.content_mapping_id == b.id,
        where:
          c.community_id == ^job.community_id and c.connection_id == ^job.connection_id and
            c.collection_id in ^ids,
        order_by: [c.collection_id, c.source_collection_key, n.node_key],
        select: %{
          collection: c.collection_id,
          source: c.source_collection_key,
          node: n.node_key,
          type: n.node_type,
          tree_node_id: n.tree_node_id,
          content_key: n.content_key,
          article_id: b.article_id,
          baseline: b.baseline,
          revision: b.revision,
          mapping_id: b.id,
          navigation_mapping_id: n.id,
          retained: d.fingerprint,
          navigation_retained: n.retained,
          navigation_digest: n.navigation_digest
        }
      )
    )
  end

  defp check_trash(_, []), do: {:ok, :pass}

  defp check_trash(job, rows) do
    positions = MapSet.new(rows, &{&1.collection, &1.tree_node_id})
    collections = Enum.uniq(Enum.map(rows, & &1.collection))
    nodes = Enum.uniq(Enum.map(rows, & &1.tree_node_id))

    trashed =
      Repo.all(
        from(n in DocsTrashedTreeNode,
          where:
            n.community_id == ^job.community_id and n.collection_id in ^collections and
              n.node_id in ^nodes,
          select: {n.collection_id, n.node_id}
        )
      )

    if Enum.any?(trashed, &MapSet.member?(positions, &1)) do
      {:error, :import_forbidden}
    else
      {:ok, :pass}
    end
  end

  defp authorize(rows, articles, actor, community) do
    allowed =
      Enum.all?(rows, fn row ->
        case articles[row.article_id] do
          nil ->
            true

          article ->
            site = %{community | docs_collection_id: row.collection}

            Enum.all?([:read_draft, :edit], fn action ->
              match?({:ok, _}, CMS.Gate.Access.Check.article(actor, action, article, site))
            end)
        end
      end)

    if allowed, do: {:ok, :pass}, else: {:error, :import_forbidden}
  end

  defp project([], _, _, _, _, _, _), do: []

  defp project(rows, selected, ids, article_ids, audience, community, job) do
    bodies = bodies(article_ids)

    nodes =
      Repo.all(from(t in DocsTreeNode, where: t.collection_id in ^ids and t.stage == :draft))

    by_node = Map.new(nodes, &{{&1.collection_id, &1.node_id}, &1})
    by_source = Map.new(rows, &{{&1.collection, &1.tree_node_id}, &1.node})
    navigation = navigation_index(community, ids, nodes, rows, by_source)
    assets = images(community.id, article_ids)
    contents = source_contents(job)
    index = Map.merge(navigation, %{assets: assets, contents: contents})

    for row <- rows,
        target = selected[row.collection],
        row.source in target["sourceCollectionKeys"] do
      node = by_node[{row.collection, row.tree_node_id}]

      base =
        Map.put(
          row.baseline || %{"codecVersion" => "plate-v1"},
          "navigationDigest",
          row.navigation_digest
        )

      local = local(row, node, index, bodies[row.article_id])

      binding = %{
        "targetKey" => target["targetKey"],
        "sourceCollectionKey" => row.source,
        "nodeKey" => row.node,
        "contentKey" => row.content_key,
        "articleId" => row.article_id,
        "treeNodeId" => row.tree_node_id,
        "mappingId" => row.mapping_id,
        "mappingRevision" => row.revision,
        "base" => base,
        "local" => local,
        "audienceDigest" => audience[row.article_id],
        "authorized" => true,
        "retained" => row.retained
      }

      if is_nil(row.content_key) do
        Map.merge(binding, %{
          "navigationMappingId" => row.navigation_mapping_id,
          "retained" => row.navigation_retained
        })
      else
        binding
      end
    end
  end

  defp bodies([]), do: %{}

  defp bodies(ids) do
    public =
      Repo.all(
        from(b in ArticlePublicBody,
          join: public in ArticlePublic,
          on: public.article_id == b.article_id and public.snapshot_id == b.snapshot_id,
          where: b.article_id in ^ids,
          select: {b.article_id, b.snapshot_id, b.json, public.title}
        )
      )

    drafts =
      Repo.all(
        from(w in ArticleWorkingCopy,
          join: b in ArticleBody,
          on: b.id == w.body_id,
          where: w.article_id in ^ids and w.scope_type == :default and w.scope_id == w.article_id,
          select: {w.article_id, w.id, w.revision, b.json, w.title}
        )
      )

    # D 只决定编辑内容。共享位置可能发布另一份 Q，即使 D 未变也要复核正式版本。
    public = Map.new(public, fn {id, ref, json, title} -> {id, {ref, json, title, ref}} end)

    Enum.reduce(drafts, public, fn {id, copy, revision, json, title}, acc ->
      public_ref =
        case public[id] do
          {_, _, _, ref} -> ref
          nil -> nil
        end

      Map.put(acc, id, {"#{copy}:#{revision}", json, title, public_ref})
    end)
  end

  defp audience([], _), do: {:ok, %{}}

  defp audience(ids, actor) do
    shared =
      Repo.all(
        from(t in DocsTreeNode,
          where: t.doc_id in ^ids and t.type == :page,
          order_by: [t.doc_id, t.community_id, t.collection_id, t.stage, t.node_id],
          select: {t.doc_id, {t.community_id, t.collection_id, t.stage, t.node_id, t.hidden}}
        )
      )
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      |> Map.filter(fn {_, positions} ->
        length(Enum.uniq_by(positions, &elem(&1, 1))) > 1
      end)

    sites =
      shared
      |> Map.values()
      |> Enum.flat_map(fn positions -> Enum.map(positions, &elem(&1, 0)) end)
      |> Enum.uniq()

    with {:ok, public} <- visible_sites(sites, nil),
         {:ok, readable} <- visible_sites(sites, actor) do
      digests =
        Map.new(shared, fn {id, positions} ->
          facts =
            Enum.map(positions, fn {site, collection, stage, node, hidden} ->
              [
                site,
                collection,
                stage,
                node,
                hidden,
                MapSet.member?(public, site),
                MapSet.member?(readable, site)
              ]
            end)

          {id, Navigation.digest(facts)}
        end)

      {:ok, digests}
    end
  end

  defp visible_sites([], _), do: {:ok, MapSet.new()}

  defp visible_sites(ids, actor) do
    case CMS.Gate.scope(Community, actor, :read, Scope.Community.public()) do
      %Ecto.Query{} = query ->
        visible = Repo.all(from(c in query, where: c.id in ^ids, select: c.id))
        {:ok, MapSet.new(visible)}

      {:error, _} = error ->
        error
    end
  end

  defp navigation_index(community, ids, nodes, rows, parents) do
    slugs =
      Repo.all(
        from(c in DocsCollection,
          join: site in Community,
          on: site.id == c.community_id,
          where: c.community_id == ^community.id and c.id in ^ids and is_nil(c.archived_at),
          select: {c.id, c.slug, site.slug}
        )
      )
      |> Map.new(fn {id, slug, site} -> {id, {slug, site}} end)

    pages =
      Map.new(
        for node <- nodes,
            node.type == :page,
            do: {{node.collection_id, node.node_id}, node.doc_id}
      )

    positions =
      for row <- rows,
          row.type == "page",
          is_binary(row.article_id),
          pages[{row.collection, row.tree_node_id}] == row.article_id do
        {{slugs[row.collection], row.tree_node_id}, [row.source, row.node, row.content_key]}
      end

    pins =
      for node <- nodes,
          node.type == :pin,
          {slug, id, nil} <- List.wrap(address(node.href)),
          slug == slugs[node.collection_id],
          into: %{} do
        {{node.collection_id, id}, node.index}
      end

    by_node = Enum.group_by(positions, fn {_, [source, key, _]} -> {source, key} end)
    by_address = Enum.group_by(positions, &elem(&1, 0))

    destinations =
      for {address, [{_, [source, key, _] = target}]} <- by_address,
          match?([_], by_node[{source, key}]),
          into: %{} do
        {address, target}
      end

    by_content = positions |> Enum.map(&elem(&1, 1)) |> Enum.group_by(&List.last/1)
    %{parents: parents, destinations: destinations, by_content: by_content, pins: pins}
  end

  defp address(href) when is_binary(href) do
    with {:ok, %URI{scheme: nil, host: nil, path: path, query: query, fragment: anchor}}
         when is_binary(path) and is_binary(query) <- URI.new(href),
         ["", site, "doc"] <- String.split(path, "/"),
         [{"collection", slug}, {"node", id}] <- Enum.sort(URI.query_decoder(query)) do
      {{slug, URI.decode(site)}, id, anchor}
    else
      _ -> nil
    end
  rescue
    ArgumentError -> nil
  end

  defp address(_), do: nil

  defp link_target(%{type: :link, href: href}, index) do
    with {slug, id, anchor} <- address(href),
         [source, key, content] <- index.destinations[{slug, id}] do
      [source, key, content, anchor]
    else
      _ -> ["unresolved", href]
    end
  end

  defp link_target(_, _), do: nil

  defp local(_, nil, _, _), do: nil
  defp local(%{article_id: id}, _, _, nil) when not is_nil(id), do: nil

  defp local(row, node, index, body) do
    parent = index.parents[{row.collection, node.parent_node_id}]
    pin = index.pins[{row.collection, node.node_id}]

    navigation =
      Navigation.digest([
        Atom.to_string(node.type),
        row.node,
        parent,
        node.index,
        node.title,
        row.content_key,
        node.hidden,
        node.unlisted,
        pin,
        link_target(node, index)
      ])

    local = %{"codecVersion" => "plate-v1", "navigationDigest" => navigation}

    case body do
      {ref, json, title, public_ref} ->
        facts = normalized(json, row, index)

        Map.merge(
          local,
          Map.merge(facts, %{
            "title" => title,
            "contentVersionRef" => ref,
            "publicSnapshotId" => public_ref,
            "localDigest" => Datasets.digest(json)
          })
        )

      nil ->
        local
    end
  end

  # 只索引实际归属当前社区及文章的已绑定资源，正文遍历时再按引用取子集。
  defp images(_, []), do: %{}

  defp images(site, ids) do
    Repo.all(
      from(r in Resource,
        join: a in CommunityAsset,
        on: a.id == r.asset_id and a.community_id == r.community_id,
        where:
          r.community_id == ^site and r.article_id in ^ids and r.status == :bound and
            a.status == :active and a.thread == :doc and a.asset_type == :image and
            a.storage == "docs-private" and a.requires_reader_access and
            a.content_hash == r.digest and a.public_ref == r.public_ref and
            a.storage_key == fragment("?::text", r.object_key) and
            a.size_bytes == r.size_bytes and a.mime_type == r.mime_type,
        select: {r.article_id, r.public_ref, r.asset_key, r.digest}
      )
    )
    |> Map.new(fn {id, ref, key, digest} -> {{id, ref}, {key, digest}} end)
  end

  defp source_contents(%Job{dataset_digest: digest} = job) when is_binary(digest) do
    case Datasets.read(job) do
      {:ok, {manifest, _}} -> Map.new(manifest["contents"], &{&1["contentKey"], &1})
      _ -> %{}
    end
  end

  defp source_contents(_), do: %{}

  defp normalized(json, row, index) do
    source = index.contents[row.content_key]
    links = source["links"] || []

    with {:ok, nodes} when is_list(nodes) <- Jason.decode(json),
         {body, assets} when is_map(assets) <- rewrite(nodes, {row, index, links}, %{}) do
      known = [row.baseline["normalizedContentDigest"], source["normalizedContentDigest"]]
      %{"normalizedContentDigest" => body_digest(body, known), "assetDigests" => assets}
    else
      {_, :unresolved_reference} ->
        %{"normalizedContentDigest" => nil, "assetDigests" => nil, "unresolvedReference" => true}

      _ ->
        %{"normalizedContentDigest" => nil, "assetDigests" => nil}
    end
  end

  # 原生清单补全了节点对应的内容键，正文可只带集合和节点。只采用与已核验摘要吻合的写法。
  defp body_digest(body, known) do
    full = Datasets.digest(Jason.encode!(canonical(body)))

    if full in known do
      full
    else
      coordinates = omit_content_keys(body)

      if coordinates == body do
        full
      else
        short = Datasets.digest(Jason.encode!(canonical(coordinates)))
        if short in known, do: short, else: full
      end
    end
  end

  defp omit_content_keys(nodes) do
    Enum.map(nodes, fn node ->
      node =
        case node do
          %{"type" => "a", "target" => %{"sourceCollectionKey" => _, "nodeKey" => _} = target} ->
            Map.put(node, "target", Map.delete(target, "contentKey"))

          _ ->
            node
        end

      case node do
        %{"children" => children} when is_list(children) ->
          Map.put(node, "children", omit_content_keys(children))

        _ ->
          node
      end
    end)
  end

  defp rewrite(nodes, context, assets) do
    Enum.map_reduce(nodes, assets, fn node, found ->
      {node, found} = reference(node, context, found)

      case node do
        %{"children" => children} when is_list(children) ->
          {children, found} = rewrite(children, context, found)
          {Map.put(node, "children", children), found}

        _ ->
          {node, found}
      end
    end)
  end

  defp reference(node, _, :unresolved_reference), do: {node, :unresolved_reference}

  defp reference(%{"type" => "img", "assetPublicRef" => ref} = node, {row, index, _}, assets) do
    case index.assets[{row.article_id, ref}] do
      {key, digest} when is_map(assets) ->
        rewritten = node |> Map.delete("assetPublicRef") |> Map.put("assetKey", key)

        case Map.get(assets, key, digest) do
          ^digest -> {rewritten, Map.put(assets, key, digest)}
          _ -> {node, nil}
        end

      _ ->
        {node, nil}
    end
  end

  defp reference(%{"type" => "a", "url" => "/" <> _ = url} = node, {row, index, links}, assets) do
    with {slug, id, anchor} <- address(url),
         [source, key, content] <- index.destinations[{slug, id}],
         target when is_map(target) <- target_for(source, key, content, row.source, index, links) do
      rewritten = node |> Map.delete("url") |> Map.put("target", target)
      {if(anchor, do: Map.put(rewritten, "anchor", anchor), else: rewritten), assets}
    else
      _ -> {node, :unresolved_reference}
    end
  end

  defp reference(node, _, assets), do: {node, assets}

  defp target_for(source, key, content, own_source, index, links) do
    explicit = %{"sourceCollectionKey" => source, "nodeKey" => key, "contentKey" => content}
    implicit = %{"contentKey" => content}
    candidates = index.by_content[content]
    preferred = Enum.filter(candidates, &(hd(&1) == own_source))
    matches = if preferred == [], do: candidates, else: preferred

    cond do
      explicit in links -> explicit
      implicit not in links -> explicit
      matches == [[source, key, content]] -> implicit
      true -> nil
    end
  end

  defp canonical(value) when is_map(value) do
    ordered =
      value
      |> Map.drop(["id", "_id"])
      |> Enum.sort_by(&elem(&1, 0))
      |> Enum.map(fn {key, child} -> {key, canonical(child)} end)

    %Jason.OrderedObject{values: ordered}
  end

  defp canonical(values) when is_list(values), do: Enum.map(values, &canonical/1)
  defp canonical(value), do: value
end
