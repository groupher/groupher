defmodule GroupherServer.CMS.Import.Difference do
  @moduledoc """
  按冻结计划中的单一操作读取三方差异。两次授权之间只取受限纯文本，
  不在事务中调用 Worker，也不向浏览器暴露对象路径、原始富文本或凭据。

      校验冻结操作 -> 读取受限片段 -> 复核权限和版本 -> 三方详情
  """

  import Ecto.Query
  alias GroupherServer.{CMS, Repo, ServiceAuth}
  alias CMS.Import.{Confirmation, Datasets, Dispatch, Jobs, Plans}
  alias CMS.Import.Model.{CollectionMapping, Job, NavigationMapping}

  alias CMS.Model.{
    ArticleAssetRef,
    ArticleBody,
    ArticlePublic,
    ArticlePublicBody,
    ArticleWorkingCopy,
    Community,
    CommunityAsset,
    DocsCollection,
    DocsTreeNode
  }

  @resource "https://import.groupher.com/internal/import/dispatch"
  @max_text 64 * 1024

  @doc "读取一项操作。文章标题、正文、导航和资源分别包含 base、source、local 三侧。"
  def read(community, job_id, actor, input) do
    with {:ok, ^job_id} <- Ecto.UUID.cast(job_id),
         {:ok, key} <- identity(input),
         {:ok, frozen} <- capture(community, job_id, actor, key),
         {:ok, body} <- read_text(frozen.body),
         {:ok, current} <- capture(community, job_id, actor, key),
         true <- current == frozen do
      {:ok, %{frozen | body: body} |> Map.delete(:digest)}
    else
      false -> {:error, :import_intent_conflict}
      {:error, _} = error -> error
      _ -> {:error, :import_input_invalid}
    end
  end

  defp identity(
         %{
           plan_revision: revision,
           target_key: target,
           source_collection_key: source,
           node_key: node,
           content_key: content
         } = input
       )
       when map_size(input) == 5 and is_integer(revision) and revision > 0 do
    keys = if is_nil(content), do: [target, source, node], else: [target, source, node, content]

    if Enum.all?(keys, &(is_binary(&1) and byte_size(&1) in 1..4_096 and String.valid?(&1))) do
      {:ok, input}
    else
      {:error, :import_input_invalid}
    end
  end

  defp identity(_), do: {:error, :import_input_invalid}

  defp capture(community, job_id, actor, key) do
    if Repo.in_transaction?() do
      {:error, :import_job_not_ready}
    else
      Repo.transact_result(fn ->
        with {:ok, site} <- Jobs.admit(community, actor),
             {:ok, job} <- Jobs.lock_owned(site.id, actor.id, job_id),
             {:ok, :pass} <- current_plan(job, key),
             {:ok, {data, digest}} <- Plans.snapshot(job),
             plan = data["plan"],
             {:ok, operation} <- operation(plan, key),
             {:ok, :pass} <- Confirmation.recheck(job, site, actor, plan, digest, plan["units"]),
             {:ok, {dataset, _}} <- Datasets.read(job),
             {:ok, binding} <- binding(data["bindings"], operation),
             {:ok, detail} <- detail(job, dataset, plan, operation, binding) do
          {:ok, Map.put(detail, :digest, digest)}
        end
      end)
    end
  end

  defp current_plan(job, key) do
    cond do
      Jobs.status(job) == :expired -> {:error, :import_attempt_stale}
      Jobs.status(job) not in [:reviewing, :failed] -> {:error, :import_job_not_ready}
      job.plan_revision != key.plan_revision -> {:error, :import_intent_conflict}
      true -> {:ok, :pass}
    end
  end

  defp operation(plan, key) do
    matches =
      Enum.filter(plan["operations"], fn row ->
        row["targetKey"] == key.target_key and
          row["sourceCollectionKey"] == key.source_collection_key and
          row["nodeKey"] == key.node_key and row["contentKey"] == key.content_key
      end)

    case matches do
      [row] -> {:ok, row}
      _ -> {:error, :import_intent_conflict}
    end
  end

  defp binding(rows, operation) do
    matches =
      Enum.filter(rows, fn row ->
        row["targetKey"] == operation["targetKey"] and
          row["sourceCollectionKey"] == operation["sourceCollectionKey"] and
          row["nodeKey"] == operation["nodeKey"]
      end)

    article_id = operation["articleId"]

    case matches do
      [row] ->
        {:ok, row}

      [] when is_nil(article_id) ->
        {:ok, nil}

      [] ->
        # 节点移动时仅接受同一目标内唯一、已授权的旧正文映射。
        case Enum.filter(rows, fn row ->
               row["targetKey"] == operation["targetKey"] and
                 row["articleId"] == operation["articleId"] and
                 row["contentKey"] == operation["contentKey"]
             end) do
          [row] -> {:ok, row}
          _ -> {:error, :import_intent_conflict}
        end

      _ ->
        {:error, :import_intent_conflict}
    end
  end

  defp detail(job, dataset, plan, operation, binding) do
    key = operation["contentKey"]
    content = Enum.find(dataset["contents"], &(&1["contentKey"] == key))
    base = binding["base"]
    target = Enum.find(plan["targets"], &(&1["targetKey"] == operation["targetKey"]))

    with true <- not is_nil(target),
         {:ok, local} <- local(job, binding),
         {:ok, navigation} <- navigation(job, dataset, plan, target, operation, binding) do
      source = if content, do: remote(job, content, job.expires_at), else: absent()
      previous = baseline(job, base, key)
      body = %{base: previous, source: source, local: local.body}

      assets = %{
        base: assets(base["assetDigests"]),
        source: source_assets(dataset, content),
        local: local.assets
      }

      article_title = article_title(dataset, content, binding)
      {:ok, %{article_title: article_title, body: body, navigation: navigation, assets: assets}}
    else
      false -> {:error, :import_intent_conflict}
      {:error, _} = error -> error
    end
  end

  # 原生包的内容标题来自首个目录位置，只参与导航展示。
  defp article_title(%{"source" => %{"platform" => "github"}}, %{} = content, binding) do
    %{
      base: title_side(binding["base"]["sourceTitle"]),
      source: title_side(content["title"]),
      local: title_side(binding["local"]["title"])
    }
  end

  defp article_title(_, _, _), do: %{base: absent(), source: absent(), local: absent()}

  defp title_side(nil), do: absent()
  defp title_side(title), do: text_side(title)

  defp baseline(_, nil, _), do: absent()
  defp baseline(_, _, nil), do: absent()

  defp baseline(job, base, key) do
    with digest when is_binary(digest) <- base["datasetDigest"],
         ref when is_binary(ref) <- base["baseRef"],
         [manifest, body_ref] <- String.split(ref, ":", parts: 2),
         %Job{} = prior <-
           Repo.get_by(Job,
             community_id: job.community_id,
             connection_id: job.connection_id,
             dataset_ref: manifest,
             dataset_digest: digest
           ),
         {:ok, {dataset, _}} <- Datasets.read(prior),
         %{} = content <- Enum.find(dataset["contents"], &(&1["contentKey"] == key)),
         true <-
           content["bodyRef"] == body_ref and content["sourceDigest"] == base["sourceDigest"],
         true <- content["normalizedContentDigest"] == base["normalizedContentDigest"],
         true <- dataset["source"]["revision"] == base["sourceRevision"] do
      remote(prior, content, job.expires_at)
    else
      _ -> unavailable()
    end
  end

  defp remote(job, content, expires_at) do
    case Regex.run(
           ~r/\Aimport\/previews\/(import-[a-f0-9-]+-analyze-[1-9][0-9]*)\/dataset\/manifest\.json\z/,
           job.dataset_ref || ""
         ) do
      [_, instance] ->
        {:remote,
         %{
           instanceId: instance,
           datasetDigest: job.dataset_digest,
           contentKey: content["contentKey"],
           normalizedContentDigest: content["normalizedContentDigest"],
           expiresAt: DateTime.to_iso8601(expires_at)
         }}

      _ ->
        unavailable()
    end
  end

  defp local(_, nil), do: {:ok, %{body: absent(), assets: absent()}}
  defp local(_, %{"articleId" => nil}), do: {:ok, %{body: absent(), assets: absent()}}

  defp local(job, binding) do
    id = binding["articleId"]
    facts = binding["local"]

    draft =
      Repo.one(
        from(w in ArticleWorkingCopy,
          join: b in ArticleBody,
          on: b.id == w.body_id and b.article_id == w.article_id,
          where:
            w.article_id == ^id and w.scope_type == :default and w.scope_id == ^id and
              b.type == :working_copy,
          select: {w.id, w.revision, b.json, b.plain_text}
        )
      )

    version =
      case draft do
        {work, revision, json, text} ->
          {"#{work}:#{revision}", :working_copy_id, work, json, text}

        nil ->
          Repo.one(
            from(p in ArticlePublic,
              join: b in ArticlePublicBody,
              on: b.article_id == p.article_id and b.snapshot_id == p.snapshot_id,
              where: p.article_id == ^id,
              select: {p.snapshot_id, :snapshot_id, p.snapshot_id, b.json, b.plain_text}
            )
          )
      end

    case version do
      {ref, field, owner, json, text} ->
        if ref == facts["contentVersionRef"] and Datasets.digest(json) == facts["localDigest"] do
          {:ok, %{body: text_side(text), assets: local_assets(job, id, field, owner, facts)}}
        else
          {:error, :import_intent_conflict}
        end

      nil ->
        {:ok, %{body: unavailable(), assets: unavailable()}}
    end
  end

  defp local_assets(job, article, field, owner, facts) do
    rows =
      Repo.all(
        from(r in ArticleAssetRef,
          join: asset in CommunityAsset,
          on: asset.id == r.asset_id and asset.community_id == r.community_id,
          where:
            field(r, ^field) == ^owner and r.community_id == ^job.community_id and
              asset.status == :active,
          order_by: [r.position, r.id],
          select: asset
        )
      )

    if Enum.all?(rows, fn asset ->
         not asset.requires_reader_access or
           CMS.Import.DocAssets.authorize_ref(asset, %{article_id: article}) == {:ok, :pass}
       end) do
      assets(facts["assetDigests"])
    else
      unavailable()
    end
  end

  defp source_assets(_, nil), do: absent()

  defp source_assets(dataset, content) do
    selected = MapSet.new(content["assetKeys"])

    assets =
      for item <- dataset["assets"], MapSet.member?(selected, item["assetKey"]), into: %{} do
        {item["assetKey"], item["digest"]}
      end

    assets(assets)
  end

  defp assets(nil), do: absent()

  defp assets(values) when is_map(values) do
    available(Enum.map(Enum.sort(values), fn {key, digest} -> %{key: key, digest: digest} end))
  end

  defp navigation(job, dataset, plan, target, operation, binding) do
    collections = Map.new(dataset["collections"], &{&1["sourceCollectionKey"], &1})

    actions =
      Map.new(plan["decisions"], &{CMS.Import.Planning.Input.decision_key(&1), &1["action"]})

    facts = %{collections: collections, targets: [target], actions: actions, bindings: %{}}

    with {:ok, nodes} <- CMS.Import.Planning.Navigation.collect(facts) do
      node =
        Enum.find(
          nodes,
          &(&1.collection == operation["sourceCollectionKey"] and
              &1.key == operation["nodeKey"])
        )

      source = if node, do: available(node.baseline), else: absent()
      navigation_sides(job, plan, target, source, binding)
    end
  end

  defp navigation_sides(job, plan, target, source, binding) do
    case binding do
      nil ->
        {:ok, %{base: absent(), source: source, local: absent()}}

      row ->
        id = target["existingCollectionId"]

        mapping =
          Repo.one(
            from(n in NavigationMapping,
              join: m in CollectionMapping,
              on: m.id == n.collection_mapping_id,
              where:
                m.community_id == ^job.community_id and m.connection_id == ^job.connection_id and
                  m.collection_id == ^id and
                  m.source_collection_key == ^row["sourceCollectionKey"] and
                  n.node_key == ^row["nodeKey"] and n.tree_node_id == ^row["treeNodeId"]
            )
          )

        case mapping do
          %NavigationMapping{} ->
            base =
              if mapping.navigation_baseline,
                do: available(mapping.navigation_baseline),
                else: unavailable()

            local = local_navigation(job, plan, id, row)
            {:ok, %{base: base, source: source, local: local}}

          nil ->
            {:error, :import_intent_conflict}
        end
    end
  end

  defp local_navigation(job, plan, collection_id, row) do
    nodes =
      Repo.all(
        from(n in DocsTreeNode,
          where:
            n.community_id == ^job.community_id and n.collection_id == ^collection_id and
              n.stage == :draft
        )
      )

    case Enum.find(nodes, &(&1.node_id == row["treeNodeId"])) do
      nil ->
        absent()

      node ->
        positions = navigation_positions(job, plan)
        parent = positions[{collection_id, node.parent_node_id}]

        pin =
          Enum.find(nodes, fn candidate ->
            candidate.type == :pin and
              address(candidate.href, positions) == {collection_id, node.node_id, nil}
          end)

        with {:ok, target, anchor} <- local_target(node, positions) do
          available(%{
            nodeType: Atom.to_string(node.type),
            nodeKey: row["nodeKey"],
            parentKey: parent && parent.key,
            index: node.index,
            title: node.title,
            contentKey: row["contentKey"],
            hidden: node.hidden,
            unlisted: node.unlisted,
            pinIndex: pin && pin.index,
            target: target,
            anchor: anchor
          })
        else
          _ -> unavailable()
        end
    end
  end

  defp navigation_positions(job, plan) do
    ids = Enum.map(plan["targets"], & &1["existingCollectionId"]) |> Enum.reject(&is_nil/1)

    Repo.all(
      from(n in NavigationMapping,
        join: m in CollectionMapping,
        on: m.id == n.collection_mapping_id,
        join: c in DocsCollection,
        on: c.id == m.collection_id and c.community_id == m.community_id,
        join: site in Community,
        on: site.id == m.community_id,
        where:
          m.community_id == ^job.community_id and m.connection_id == ^job.connection_id and
            m.collection_id in ^ids and is_nil(c.archived_at),
        select:
          {{m.collection_id, n.tree_node_id},
           %{
             key: n.node_key,
             source: m.source_collection_key,
             content: n.content_key,
             slug: c.slug,
             site: site.slug,
             type: n.node_type
           }}
      )
    )
    |> Map.new()
  end

  defp local_target(%{type: :link, href: href}, positions) do
    with {collection, id, anchor} <- address(href, positions),
         %{type: "page"} = target <- positions[{collection, id}] do
      {:ok,
       %{sourceCollectionKey: target.source, nodeKey: target.key, contentKey: target.content},
       anchor}
    else
      _ -> {:error, :import_intent_conflict}
    end
  end

  defp local_target(_, _), do: {:ok, nil, nil}

  defp address(href, positions) when is_binary(href) do
    with {:ok, %URI{scheme: nil, host: nil, path: path, query: query, fragment: anchor}}
         when is_binary(path) and is_binary(query) <- URI.new(href),
         ["", site, "doc"] <- String.split(path, "/"),
         [{"collection", slug}, {"node", id}] <- Enum.sort(URI.query_decoder(query)),
         site = URI.decode(site),
         {{collection, ^id}, _} <-
           Enum.find(positions, fn {{_, node}, position} ->
             node == id and position.slug == slug and position.site == site
           end) do
      {collection, id, anchor}
    else
      _ -> nil
    end
  rescue
    ArgumentError -> nil
  end

  defp address(_, _), do: nil

  defp read_text(body) do
    with {:ok, base} <- fetch(body.base),
         {:ok, source} <- fetch(body.source) do
      {:ok, %{body | base: base, source: source}}
    end
  end

  defp fetch({:remote, input}) do
    config = Application.get_env(:groupher_server, Dispatch, [])
    origin = config[:origin]

    with true <- is_binary(origin) and origin != "",
         {:ok, token} <- ServiceAuth.client_token(@resource, ["import:dispatch"]),
         {:ok, response} <-
           Req.post(String.trim_trailing(origin, "/") <> "/internal/import/difference-body",
             json: input,
             headers: [{"authorization", "Bearer " <> token}],
             redirect: false,
             retry: false,
             decode_body: false,
             receive_timeout: 5_000,
             plug: config[:plug]
           ) do
      worker_result(response)
    else
      _ -> {:ok, unavailable()}
    end
  end

  defp fetch(side), do: {:ok, side}

  defp worker_result(%{status: 200, body: bytes})
       when is_binary(bytes) and byte_size(bytes) <= 400_000 do
    case Jason.decode(bytes) do
      {:ok, %{"text" => text, "truncated" => truncated} = payload}
      when map_size(payload) == 2 and is_binary(text) and byte_size(text) <= @max_text and
             is_boolean(truncated) ->
        {:ok, %{text_side(text) | truncated: truncated}}

      _ ->
        {:error, :import_proof_invalid}
    end
  end

  defp worker_result(%{status: 409, body: bytes}) when is_binary(bytes) do
    case Jason.decode(bytes) do
      {:ok, %{"errorCode" => "import_attempt_stale"}} -> {:ok, side("expired", nil)}
      _ -> {:error, :import_proof_invalid}
    end
  end

  defp worker_result(%{status: status}) when status in [401, 403], do: {:error, :import_forbidden}
  defp worker_result(%{status: 410}), do: {:ok, side("expired", nil)}

  defp worker_result(%{status: status}) when status == 404 or status >= 500 do
    {:ok, unavailable()}
  end

  defp worker_result(_), do: {:error, :import_proof_invalid}

  defp text_side(text) when is_binary(text) do
    truncated = byte_size(text) > @max_text
    text = if truncated, do: utf8_prefix(text, @max_text), else: text

    text =
      String.replace(
        text,
        ~r/[\x00-\x08\x0B\x0C\x0E-\x1F\x7F\x{202A}-\x{202E}\x{2066}-\x{2069}]/u,
        ""
      )

    %{available(text) | truncated: truncated}
  end

  defp text_side(_), do: unavailable()

  defp utf8_prefix(text, size) do
    case :binary.at(text, size) do
      byte when byte in 128..191 -> utf8_prefix(text, size - 1)
      _ -> binary_part(text, 0, size)
    end
  end

  defp available(value), do: side("available", value)
  defp absent, do: side("absent", nil)
  defp unavailable, do: side("unavailable", nil)
  defp side(status, value), do: %{status: status, value: value, truncated: false}
end
