defmodule GroupherServer.CMS.Import.LocalComparisonTest do
  use GroupherServer.TestMate, async: false

  alias CMS.DocTree.Commands.BeginEdit
  alias CMS.Import.{Bindings, Datasets, FlowHelpers}
  alias CMS.Import.DocAssets.Resource
  alias CMS.Import.Model.{CollectionMapping, Connection, ContentMapping, Job, NavigationMapping}
  alias CMS.Import.Planning.Comparison
  alias CMS.Model.{ArticleBody, ArticleWorkingCopy, CommunityAsset, DocsTreeNode}

  test "本地正文还原图片键和带锚点的链接，只计入实际引用且属于本篇的资源" do
    {site, doc, _, actor} = mock_article(:doc)

    node =
      Repo.get_by!(DocsTreeNode,
        collection_id: site.docs_collection_id,
        stage: :draft,
        doc_id: doc.id
      )

    connection =
      Repo.insert!(%Connection{
        community_id: site.id,
        platform: :archive,
        source_ref: Ecto.UUID.generate()
      })

    job =
      Repo.insert!(%Job{
        community_id: site.id,
        actor_id: actor.id,
        connection_id: connection.id,
        command_id: Ecto.UUID.generate(),
        source_info: %{"platform" => "archive"},
        expires_at: DateTime.add(DateTime.utc_now(:second), 3600),
        status: :completed,
        plan_revision: 1
      })

    mapping =
      Repo.insert!(%CollectionMapping{
        community_id: site.id,
        connection_id: connection.id,
        collection_id: site.docs_collection_id,
        source_collection_key: "manual"
      })

    Repo.insert!(%NavigationMapping{
      collection_mapping_id: mapping.id,
      node_type: "page",
      content_key: "intro",
      node_key: "intro",
      tree_node_id: node.node_id,
      navigation_digest: Datasets.digest("nav")
    })

    Repo.insert!(%ContentMapping{
      community_id: site.id,
      connection_id: connection.id,
      collection_id: site.docs_collection_id,
      content_key: "intro",
      article_id: doc.id,
      baseline: %{"codecVersion" => "plate-v1"},
      revision: 1
    })

    assert {:ok, opened} =
             BeginEdit.execute(site, doc.id, doc.snapshot_id, actor, Ecto.UUID.generate())

    work = Repo.get!(ArticleWorkingCopy, opened.working_copy_id)
    body = Repo.get!(ArticleBody, work.body_id)
    image = bind_image(job, doc.id, "diagram")
    bind_image(job, doc.id, "unused")
    slug = Repo.get!(CMS.Model.DocsCollection, site.docs_collection_id).slug
    href = "/#{site.slug}/doc?collection=#{slug}&node=#{node.node_id}#section"

    stored = [
      %{"type" => "img", "assetPublicRef" => image.public_ref, "id" => "temporary"},
      %{"type" => "a", "url" => href, "children" => [%{"text" => "Guide", "_id" => "temporary"}]}
    ]

    Repo.update!(Ecto.Changeset.change(body, json: Jason.encode!(stored)))

    target = %{
      "targetKey" => "desktop",
      "existingCollectionId" => site.docs_collection_id,
      "sourceCollectionKeys" => ["manual"]
    }

    assert {:ok, [%{"local" => local}]} = Bindings.read(job, site, actor, [target])
    assert local["assetDigests"] == %{"diagram" => image.digest}

    canonical =
      ~s|[{"assetKey":"diagram","type":"img"},{"anchor":"section","children":[{"text":"Guide"}],"target":{"contentKey":"intro","nodeKey":"intro","sourceCollectionKey":"manual"},"type":"a"}]|

    assert local["normalizedContentDigest"] == Datasets.digest(canonical)

    # 清单已补全 contentKey，但原生正文只写了来源集合和节点。
    short = String.replace(canonical, ~s|"contentKey":"intro",|, "")

    source = %{
      "contentKey" => "intro",
      "normalizedContentDigest" => Datasets.digest(short),
      "links" => [
        %{"sourceCollectionKey" => "manual", "nodeKey" => "intro", "contentKey" => "intro"}
      ]
    }

    manifest = Jason.encode!(%{"contents" => [source]})
    assert {:ok, _} = Datasets.save(job, %{manifest: manifest, blockers: []})
    job = %{job | dataset_digest: Datasets.digest(manifest)}
    assert {:ok, [%{"local" => restored}]} = Bindings.read(job, site, actor, [target])
    assert restored["normalizedContentDigest"] == source["normalizedContentDigest"]
    assert restored["assetDigests"] == local["assetDigests"]

    missing = [%{"type" => "a", "url" => String.replace(href, node.node_id, "missing")}]
    Repo.update!(Ecto.Changeset.change(body, json: Jason.encode!(missing)))
    assert {:ok, [%{"local" => blocked}]} = Bindings.read(job, site, actor, [target])
    assert blocked["unresolvedReference"]
    assert is_nil(blocked["normalizedContentDigest"])

    invalid = [%{"type" => "img", "assetPublicRef" => "asset_missing"}]
    Repo.update!(Ecto.Changeset.change(body, json: Jason.encode!(invalid)))
    assert {:ok, [%{"local" => rejected}]} = Bindings.read(job, site, actor, [target])
    assert is_nil(rejected["assetDigests"])
    assert is_nil(rejected["normalizedContentDigest"])
  end

  test "正文与资源联合比较，语义相同只推进基线，双方附件不同则冲突" do
    for {local, source, expected} <- [
          {"original", "original", "skip"},
          {"local", "original", "keepLocal"},
          {"original", "source", "update"},
          {"same", "same", "advanceBaseline"},
          {"local", "source", "conflict"}
        ] do
      input = FlowHelpers.dataset()
      [item] = input["contents"]
      content = %{item | "assetKeys" => ["diagram"]}

      base = %{
        "codecVersion" => "plate-v1",
        "navigationDigest" => "nav",
        "sourceTitle" => item["title"],
        "normalizedContentDigest" => item["normalizedContentDigest"],
        "localDigest" => "before",
        "assetDigests" => %{"diagram" => Datasets.digest("original")}
      }

      current = %{
        "codecVersion" => base["codecVersion"],
        "navigationDigest" => base["navigationDigest"],
        "normalizedContentDigest" => base["normalizedContentDigest"],
        "title" => item["title"],
        "localDigest" => "after",
        "assetDigests" => %{"diagram" => Datasets.digest(local)}
      }

      binding = %{
        "base" => base,
        "local" => current,
        "treeNodeId" => "node",
        "articleId" => Ecto.UUID.generate(),
        "targetKey" => "desktop",
        "contentKey" => "intro"
      }

      node = %{
        target: "desktop",
        collection: "manual",
        key: "intro",
        content: "intro",
        kind: "page",
        parent: nil,
        index: 0,
        digest: "nav",
        order_normalized: false,
        pinned: false,
        link: nil
      }

      facts = %{
        dataset: input,
        source_key: "manual",
        decisions: [],
        actions: %{},
        confirmations: MapSet.new(),
        bindings: %{{"desktop", "manual", "intro"} => binding},
        contents: %{"intro" => content},
        assets: %{"diagram" => %{"digest" => Datasets.digest(source)}},
        sharing: %{shared: MapSet.new()}
      }

      assert {:ok, [operation]} = Comparison.operations([node], facts)
      assert operation["contentDecision"] == expected
      assert operation["comparison"]["assets"]["local"] == current["assetDigests"]

      blocked =
        put_in(
          facts,
          [:bindings, {"desktop", "manual", "intro"}, "local", "unresolvedReference"],
          true
        )

      assert {:ok, [%{"conflict" => "unresolvedReference"}]} =
               Comparison.operations([node], blocked)
    end
  end

  defp bind_image(job, article, key) do
    ref = "asset_" <> Ecto.UUID.generate()
    object = Ecto.UUID.generate()
    digest = Datasets.digest(key)

    asset =
      %CommunityAsset{}
      |> CommunityAsset.changeset(%{
        community_id: job.community_id,
        public_ref: ref,
        url: "/api/docs/assets/" <> ref,
        size_bytes: 32,
        content_hash: digest,
        mime_type: "image/png",
        storage: "docs-private",
        storage_key: object,
        thread: :doc,
        asset_type: :image
      })
      |> Ecto.Changeset.put_change(:requires_reader_access, true)
      |> Repo.insert!()

    Repo.insert!(%Resource{
      job_id: job.id,
      community_id: job.community_id,
      actor_id: job.actor_id,
      plan_revision: 1,
      target_key: "desktop",
      content_key: "intro",
      asset_key: key,
      object_key: object,
      public_ref: ref,
      digest: digest,
      size_bytes: 32,
      mime_type: "image/png",
      status: :bound,
      article_id: article,
      asset_id: asset.id,
      expires_at: job.expires_at
    })
  end
end
