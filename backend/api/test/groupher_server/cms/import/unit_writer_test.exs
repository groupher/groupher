defmodule GroupherServer.CMS.Import.UnitWriterTest do
  use GroupherServer.TestMate, async: false

  alias CMS.Articles.MutationLock
  alias CMS.DocTree.{DefaultCopy, WorkspacePersist}
  alias CMS.DocTree.Commands.{Enqueue, ReleaseQueue}
  alias CMS.DocTree.Publish.Queue
  alias CMS.DocTree.Workflows.Import.{Locks, Materialize, References, UnitWriter}
  alias CMS.Docs.Collections
  alias CMS.Import.{Confirmation, Dispatch, FlowHelpers, Jobs, Plans, Staging, Units}
  alias CMS.Import.DocAssets.Resource
  alias CMS.Import.Model.Job.Attempt
  alias CMS.Import.Model.Job

  alias CMS.Model.{
    Article,
    ArticlePublic,
    ArticleSnapshot,
    ArticleWorkingCopy,
    DocsQueueArticle,
    DocsTreeNode
  }

  setup do
    {:ok, actor} = db_insert(:user)
    {:ok, community} = mock_community(actor)
    {:ok, primary} = Collections.ensure_default(community)
    {:ok, cloud} = Collections.create(community, %{slug: "cloud", title: "Cloud"})
    job = %Job{community_id: community.id, actor_id: actor.id}
    {:ok, actor: actor, primary: primary, cloud: cloud, job: job}
  end

  test "导入权限不能替代创建集合权限，授权后在工作流事务内创建", ctx do
    {:ok, importer} = db_insert(:user)

    target = %{
      target_key: "sdk",
      collection_id: nil,
      new_collection_spec: %{"name" => "SDK", "slug" => "sdk"}
    }

    locked = %{community: ctx.primary, actor: importer, targets: [target]}

    simu_conn(:user, importer,
      passport: %{
        global: %{is_root: false, permissions: %{}},
        communities: %{ctx.primary.slug => %{permissions: %{"doc.import" => true}}},
        community_permissions: %{}
      }
    )

    assert {:error, :import_forbidden} = Repo.transact_result(fn -> Locks.targets(locked) end)
    assert {:error, :invalid_docs_collection} = Collections.by_slug(ctx.primary, "sdk")

    simu_conn(:user, importer,
      passport: %{
        global: %{is_root: false, permissions: %{}},
        communities: %{
          ctx.primary.slug => %{
            permissions: %{"doc.import" => true, "doc.queue.configure" => true}
          }
        },
        community_permissions: %{}
      }
    )

    assert {:ok, {[%{collection_id: id}], %{"sdk" => tree}}} =
             Repo.transact_result(fn ->
               with {:ok, targets, trees} <- Locks.targets(locked), do: {:ok, {targets, trees}}
             end)

    assert tree.community.docs_collection_id == id
    assert tree.queue.collection_id == id
    assert tree.rows == []
  end

  test "图片按出现顺序核对资源绑定，允许重复引用并拒绝缺图与错配" do
    first = %{"type" => "img", "assetPublicRef" => "asset_a", "children" => [%{"text" => ""}]}
    second = %{first | "assetPublicRef" => "asset_b"}
    refs = %{"diagram" => "asset_a", "photo" => "asset_b"}
    keys = ["diagram", "photo"]
    body = fn nodes -> %{"json" => Jason.encode!(nodes)} end

    assert {:ok, :pass} = UnitWriter.verify_images(body.([first, second, first]), keys, refs)
    assert {:error, :doc_image_unavailable} = UnitWriter.verify_images(body.([first]), keys, refs)

    assert {:error, :doc_image_unavailable} =
             UnitWriter.verify_images(body.([second, first]), keys, refs)

    nested = %{"type" => "p", "children" => [first]}
    assert {:error, :doc_image_unavailable} = UnitWriter.verify_images(body.([nested]), [], %{})

    assert {:error, :doc_image_unavailable} =
             UnitWriter.verify_images(
               body.([Map.put(first, "src", "https://example.org")]),
               keys,
               refs
             )
  end

  test "新文章图片绑定失败时回滚临时默认副本和文章身份", ctx do
    FlowHelpers.secret()

    simu_conn(:user, ctx.actor,
      passport: %{
        global: %{is_root: false, permissions: %{}},
        communities: %{ctx.primary.slug => %{permissions: %{"doc.import" => true}}},
        community_permissions: %{}
      }
    )

    dataset = put_in(FlowHelpers.dataset(), ["contents", Access.at(0), "assetKeys"], ["missing"])

    asset = %{
      "assetKey" => "missing",
      "path" => "assets/image.png",
      "digest" => String.duplicate("a", 64)
    }

    reviewing = FlowHelpers.review(ctx.primary, ctx.actor, %{dataset | "assets" => [asset]})

    selected =
      FlowHelpers.select(ctx.primary, ctx.actor, reviewing, [FlowHelpers.target(ctx.primary)])

    assert {:ok, _} =
             Confirmation.confirm(ctx.primary, selected.job_id, ctx.actor, %{
               command_id: Ecto.UUID.generate(),
               plan_revision: selected.plan_revision,
               decisions: []
             })

    job = Repo.get_by!(Job, hash_id: selected.job_id)
    id = Ecto.UUID.generate()
    item = content(ctx.primary, id, "Image", nil)

    item =
      Map.merge(item, %{asset_keys: ["missing"], target_key: "desktop", content_key: "intro"})

    assert {:error, :import_intent_conflict} =
             apply_unit(%{ctx | job: job}, [{ctx.primary, nodes(id)}], [item])

    assert Repo.get(Article, id) == nil
    assert Repo.all_by(ArticleWorkingCopy, article_id: id) == []
    assert Repo.all_by(DocsTreeNode, doc_id: id) == []
  end

  test "两篇独立 intro 与一篇共享 setup 按来源位置解析，不按同名猜测", ctx do
    trees = %{
      "desktop" => %{community: ctx.primary, slug: "desktop"},
      "cloud" => %{community: ctx.cloud, slug: "cloud"}
    }

    positions =
      for {source, node, key} <- [
            {"desktop", "intro", "desktop-intro"},
            {"cloud", "intro", "cloud-intro"},
            {"desktop", "setup", "shared-setup"},
            {"cloud", "setup", "shared-setup"}
          ] do
        %{
          "targetKey" => source,
          "sourceCollectionKey" => source,
          "nodeKey" => node,
          "contentKey" => key,
          "nodeType" => "page",
          "plannedNodeId" => Ecto.UUID.generate()
        }
      end

    index = References.index(positions, trees)
    setup = %{"contentKey" => "shared-setup"}

    for source <- ["desktop", "cloud"] do
      assert {:ok, href} = References.resolve(setup, source, index)
      assert href =~ "collection=#{source}&node="
    end

    assert {:error, :import_intent_conflict} = References.resolve(setup, "sdk", index)

    assert {:error, :import_intent_conflict} =
             References.resolve(%{"contentKey" => "intro"}, "desktop", index)

    assert {:ok, fallback} =
             References.resolve(%{"contentKey" => "cloud-intro"}, "desktop", index)

    assert fallback =~ "collection=cloud&node="

    explicit = %{
      "sourceCollectionKey" => "cloud",
      "nodeKey" => "setup",
      "contentKey" => "shared-setup"
    }

    assert {:ok, href} = References.resolve(explicit, "desktop", index)
    assert href =~ "collection=cloud&node="

    assert {:error, :import_intent_conflict} =
             References.resolve(%{explicit | "contentKey" => "desktop-intro"}, "desktop", index)

    assert {:error, :import_intent_conflict} =
             References.resolve(%{explicit | "nodeKey" => "missing"}, "desktop", index)

    unauthorized = References.index(positions, %{})

    assert {:error, :import_intent_conflict} =
             References.resolve(%{"contentKey" => "cloud-intro"}, "desktop", unauthorized)

    body = %{"json" => Jason.encode!([%{"type" => "a", "url" => href, "children" => []}])}
    assert {:ok, :pass} = References.verify_body([setup], body, "cloud", index)

    assert {:error, :import_intent_conflict} =
             References.verify_body([setup], body, "desktop", index)
  end

  test "正文、导航链接和 Pin 引用同一冻结节点，拒绝错误定位", ctx do
    node_id = Ecto.UUID.generate()
    article_id = Ecto.UUID.generate()
    target = %{"sourceCollectionKey" => "manual", "nodeKey" => "intro", "contentKey" => "intro"}

    link = %{
      "type" => "link",
      "nodeKey" => "link",
      "title" => "Start",
      "target" => target,
      "anchor" => "guide%20title"
    }

    dataset =
      FlowHelpers.dataset()
      |> put_in(["collections", Access.at(0), "pins"], [%{"nodeKey" => "intro"}])
      |> update_in(
        ["collections", Access.at(0), "tabs", Access.at(0), "groups", Access.at(0), "pages"],
        &(&1 ++ [link])
      )
      |> put_in(["contents", Access.at(0), "links"], [target])

    trees = %{"desktop" => %{community: ctx.primary, slug: "docs", rows: []}}

    operations =
      for {key, type} <- [{"tab", "tab"}, {"group", "group"}, {"intro", "page"}, {"link", "link"}] do
        page? = type == "page"

        %{
          "targetKey" => "desktop",
          "sourceCollectionKey" => "manual",
          "nodeKey" => key,
          "nodeType" => type,
          "parentKey" => %{"group" => "tab", "intro" => "group", "link" => "group"}[key],
          "index" => if(type == "link", do: 1, else: 0),
          "orderNormalized" => false,
          "plannedNodeId" => if(page?, do: node_id, else: Ecto.UUID.generate()),
          "plannedArticleId" => if(page?, do: article_id),
          "contentIdentity" => if(page?, do: "guide"),
          "contentKey" => if(page?, do: "intro"),
          "contentDecision" => if(page?, do: "create"),
          "navigationDecision" => "create",
          "navigationDigest" => "nav",
          "normalizedContentDigest" => if(page?, do: "digest")
        }
      end

    href = "/#{ctx.primary.slug}/doc?collection=docs&node=#{node_id}"

    body = fn url ->
      %{"intro" => %{"json" => Jason.encode!([%{"type" => "a", "url" => url, "children" => []}])}}
    end

    assert {:ok, unit} =
             Materialize.build(
               dataset,
               operations,
               trees,
               %{},
               %{},
               body.(href <> "#body-anchor")
             )

    assert [%{article_id: ^article_id}] = unit.contents
    assert [%{nodes: nodes}] = unit.targets
    assert Enum.any?(nodes, &(&1.type == :page and &1.node_id == node_id))
    assert Enum.any?(nodes, &(&1.type == :link and &1.href == href <> "#guide%20title"))
    assert Enum.any?(nodes, &(&1.type == :pin and &1.href == href))

    # 通过真实单元事务回读草稿，核对转义片段与 Pin 的独立地址。
    raw =
      Jason.encode!([
        %{
          "type" => "p",
          "children" => [
            %{
              "type" => "a",
              "url" => href <> "#body-anchor",
              "children" => [%{"text" => "Intro"}]
            }
          ]
        }
      ])

    [item] = unit.contents
    item = put_in(item.attrs.body_bag, mock_body_bag(raw))
    assert {:ok, _} = apply_unit(ctx, [{ctx.primary, nodes}], [item])
    scope = [collection_id: ctx.primary.docs_collection_id, stage: :draft]
    assert Repo.get_by!(DocsTreeNode, [type: :link] ++ scope).href == href <> "#guide%20title"
    assert Repo.get_by!(DocsTreeNode, [type: :pin] ++ scope).href == href
    work = Repo.get_by!(ArticleWorkingCopy, article_id: article_id, scope_type: :default)
    assert Repo.preload(work, :body).body.json == raw

    assert {:error, :invalid_import_unit} =
             Materialize.build(dataset, operations, trees, %{}, %{}, body.(href <> "-wrong"))

    for invalid <- ["", "a#b", "a b", "a\\b"] do
      bad =
        put_in(
          dataset,
          [
            "collections",
            Access.at(0),
            "tabs",
            Access.at(0),
            "groups",
            Access.at(0),
            "pages",
            Access.at(1),
            "anchor"
          ],
          invalid
        )

      assert {:error, :import_intent_conflict} =
               Materialize.build(bad, operations, trees, %{}, %{}, body.(href))
    end

    assert {:error, :invalid_import_unit} =
             Materialize.build(dataset, operations, trees, %{}, %{}, body.(href <> "#bad#anchor"))
  end

  test "重排已存在的页面和 Pin 时保留本地正文，导航基线按新位置推进", ctx do
    dataset = FlowHelpers.dataset(~w(first second))
    pins = [%{"nodeKey" => "first"}, %{"nodeKey" => "second"}]
    dataset = put_in(dataset, ["collections", Access.at(0), "pins"], pins)
    trees = %{"desktop" => %{community: ctx.primary, slug: "docs", rows: []}}

    operations =
      for {key, type, parent, position} <- [
            {"tab", "tab", nil, 0},
            {"group", "group", "tab", 0},
            {"first", "page", "group", 0},
            {"second", "page", "group", 1}
          ] do
        page = type == "page"

        %{
          "targetKey" => "desktop",
          "sourceCollectionKey" => "manual",
          "nodeKey" => key,
          "nodeType" => type,
          "parentKey" => parent,
          "index" => position,
          "orderNormalized" => false,
          "plannedNodeId" => Ecto.UUID.generate(),
          "plannedArticleId" => if(page, do: Ecto.UUID.generate()),
          "contentKey" => if(page, do: key),
          "contentIdentity" => if(page, do: key),
          "contentDecision" => if(page, do: "create"),
          "navigationDecision" => "create",
          "navigationDigest" => "before",
          "normalizedContentDigest" => "original"
        }
      end

    bodies = Map.new(~w(first second), &{&1, mock_body_bag(mock_rich_text(&1))})
    assert {:ok, initial} = Materialize.build(dataset, operations, trees, %{}, %{}, bodies)
    [target] = initial.targets
    trees = put_in(trees["desktop"].rows, target.nodes)
    path = ["collections", Access.at(0), "tabs", Access.at(0), "groups", Access.at(0), "pages"]

    changed =
      dataset
      |> update_in(path, &Enum.reverse/1)
      |> update_in(["collections", Access.at(0), "pins"], &Enum.reverse/1)

    bindings =
      Map.new(initial.mappings, fn row ->
        {{"desktop", "manual", row.node_key},
         %{
           "treeNodeId" => row.tree_node_id,
           "articleId" => row.article_id,
           "authorized" => true,
           "base" => row.baseline,
           "local" => row.baseline
         }}
      end)

    updates =
      for row <- operations do
        page = row["nodeType"] == "page"

        Map.merge(row, %{
          "treeNodeId" => row["plannedNodeId"],
          "articleId" => row["plannedArticleId"],
          "index" => if(page, do: 1 - row["index"], else: 0),
          "navigationDecision" => if(page, do: "update", else: "skip"),
          "navigationDigest" => if(page, do: "after", else: "before"),
          "contentDecision" => if(page, do: "keepLocal"),
          "normalizedContentDigest" => "changed"
        })
      end

    assert {:ok, result} = Materialize.build(changed, updates, trees, %{}, bindings, %{})
    assert result.contents == []
    [target] = result.targets

    for type <- [:page, :pin] do
      nodes = target.nodes |> Enum.filter(&(&1.type == type)) |> Enum.sort_by(& &1.index)
      assert Enum.map(nodes, &{&1.title, &1.index}) == [{"second", 0}, {"first", 1}]
    end

    for key <- ~w(first second) do
      row = Enum.find(result.mappings, &(&1.node_key == key))
      assert row.content_decision == "keepLocal"
      assert row.navigation_decision == "update"
      assert row.baseline["navigationDigest"] == "after"
      assert row.baseline["normalizedContentDigest"] == "original"
    end

    # 反向保留导航时，正文可以推进，旧标题和位置仍保留。
    body_only =
      for row <- updates do
        if row["nodeKey"] == "first" do
          %{row | "navigationDecision" => "keepLocal", "contentDecision" => "update"}
        else
          %{
            row
            | "navigationDecision" => "skip",
              "contentDecision" => if(row["nodeType"] == "page", do: "skip")
          }
        end
      end

    first = Enum.find(initial.contents, &(&1.content_key == "first"))
    states = %{first.article_id => :existing}

    assert {:ok, updated} =
             Materialize.build(
               changed,
               body_only,
               trees,
               states,
               bindings,
               Map.take(bodies, ["first"])
             )

    assert [%{content_decision: "update", navigation_decision: "keepLocal"} = mapping] =
             updated.mappings

    assert mapping.baseline["navigationDigest"] == "before"
    assert mapping.baseline["normalizedContentDigest"] == "changed"
    assert [%{nodes: nodes}] = updated.targets
    assert Enum.find(nodes, &(&1.doc_id == first.article_id)).index == 0

    skipped =
      Enum.map(operations, fn row ->
        if row["nodeKey"] == "first" do
          Map.merge(row, %{
            "decision" => "skip",
            "pinSkipped" => true,
            "contentDecision" => nil,
            "navigationDecision" => "skip"
          })
        else
          row
        end
      end)

    empty = put_in(trees["desktop"].rows, [])

    assert {:ok, partial} =
             Materialize.build(dataset, skipped, empty, %{}, %{}, Map.take(bodies, ["second"]))

    assert [%{article_id: _}] = partial.contents
    [target] = partial.targets
    assert Enum.filter(target.nodes, &(&1.type == :pin)) |> Enum.map(& &1.title) == ["second"]
    refute Enum.any?(target.nodes, &(&1.title == "first"))
  end

  test "冻结计划的共享身份只生成一次正文，独立目标各自分配身份", ctx do
    page = %{"type" => "page", "nodeKey" => "page", "contentKey" => "guide", "title" => "Guide"}
    group = %{"nodeKey" => "group", "title" => "Group", "pages" => [page]}
    tab = %{"nodeKey" => "tab", "title" => "Docs", "groups" => [group]}

    dataset = %{
      "source" => %{"revision" => "revision"},
      "codecVersion" => "plate-v1",
      "assets" => [],
      "collections" => [%{"sourceCollectionKey" => "source", "tabs" => [tab], "pins" => []}],
      "contents" => [
        %{
          "contentKey" => "guide",
          "sourceDigest" => "source-digest",
          "bodyRef" => "guide.json",
          "normalizedContentDigest" => "digest",
          "title" => "Guide",
          "links" => [],
          "assetKeys" => []
        }
      ]
    }

    trees = %{
      "desktop" => %{community: ctx.primary, rows: []},
      "cloud" => %{community: ctx.cloud, rows: []}
    }

    shared_id = Ecto.UUID.generate()

    operations =
      for target <- ["desktop", "cloud"], type <- ["tab", "group", "page"] do
        page? = type == "page"

        %{
          "targetKey" => target,
          "sourceCollectionKey" => "source",
          "nodeKey" => type,
          "nodeType" => type,
          "parentKey" => %{"group" => "tab", "page" => "group"}[type],
          "index" => 0,
          "orderNormalized" => false,
          "plannedNodeId" => Ecto.UUID.generate(),
          "plannedArticleId" => if(page?, do: shared_id),
          "contentKey" => if(page?, do: "guide"),
          "contentIdentity" => if(page?, do: "shared"),
          "contentDecision" =>
            if(page?, do: if(target == "desktop", do: "create", else: "reuse")),
          "navigationDecision" => "create",
          "navigationDigest" => "nav",
          "normalizedContentDigest" => if(page?, do: "digest")
        }
      end

    bodies = %{"guide" => mock_body_bag(mock_rich_text("Guide"))}
    assert {:ok, shared} = Materialize.build(dataset, operations, trees, %{}, %{}, bodies)
    assert [%{article_id: id}] = shared.contents

    assert Enum.all?(shared.targets, fn target ->
             Enum.any?(target.nodes, &(&1.type == :page and &1.doc_id == id))
           end)

    separate =
      Enum.map(operations, fn
        %{"targetKey" => "cloud", "nodeType" => "page"} = row ->
          %{
            row
            | "plannedArticleId" => Ecto.UUID.generate(),
              "contentIdentity" => "independent",
              "contentDecision" => "create"
          }

        row ->
          row
      end)

    assert {:ok, independent} = Materialize.build(dataset, separate, trees, %{}, %{}, bodies)
    assert [first, second] = independent.contents
    refute first.article_id == second.article_id
  end

  test "双集合共享 PNG 的单元重试复用暂存，原子提交三篇正文、四个位置及 Link 和 Pin", ctx do
    FlowHelpers.secret()

    simu_conn(:user, ctx.actor,
      passport: %{
        global: %{is_root: true, permissions: %{}},
        communities: %{ctx.primary.slug => %{permissions: %{"doc.import" => true}}},
        community_permissions: %{}
      }
    )

    {dataset, bodies, png} = shared_dataset()
    reviewing = FlowHelpers.review(ctx.primary, ctx.actor, dataset)

    targets =
      for key <- ~w(desktop cloud) do
        %{
          target_key: key,
          source_collection_keys: [key],
          new_collection_spec: %{
            name: key,
            slug: "import-" <> key,
            request_key: Ecto.UUID.generate()
          }
        }
      end

    choices =
      for key <- ~w(desktop cloud), do: %{target_key: key, content_key: "setup", action: "share"}

    selected = FlowHelpers.select(ctx.primary, ctx.actor, reviewing, targets, choices)

    assert {:ok, _} =
             Confirmation.confirm(ctx.primary, selected.job_id, ctx.actor, %{
               command_id: Ecto.UUID.generate(),
               plan_revision: selected.plan_revision,
               decisions: choices
             })

    job = Repo.get_by!(Job, hash_id: selected.job_id)
    assert {:ok, {plan, _}} = Plans.frozen(job)
    [unit] = plan["units"]
    desktop = Enum.filter(plan["operations"], &(&1["sourceCollectionKey"] == "desktop"))
    parent = Enum.find(desktop, &(&1["nodeKey"] == "start"))
    assert parent["orderNormalized"] == true

    children =
      desktop |> Enum.filter(&(&1["parentKey"] == "start")) |> Enum.sort_by(& &1["index"])

    assert Enum.map(children, & &1["nodeKey"]) == ~w(more intro shortcut)
    pages = Enum.filter(plan["operations"], &(&1["nodeType"] == "page"))
    assert length(pages) == 4

    [writer] =
      Enum.filter(pages, &(&1["contentKey"] == "setup" and &1["contentDecision"] == "create"))

    key = claim_unit(job, unit, 1)
    ref = "asset_" <> Ecto.UUID.generate()
    [asset] = dataset["assets"]

    resource =
      Repo.insert!(%Resource{
        job_id: job.id,
        actor_id: ctx.actor.id,
        community_id: ctx.primary.id,
        plan_revision: job.plan_revision,
        target_key: writer["targetKey"],
        content_key: "setup",
        asset_key: asset["assetKey"],
        digest: asset["digest"],
        object_key: Ecto.UUID.generate(),
        public_ref: ref,
        mime_type: "image/png",
        size_bytes: byte_size(png),
        status: :staged,
        expires_at: job.expires_at
      })

    trees = %{
      "desktop" => %{community: ctx.primary, slug: "import-desktop"},
      "cloud" => %{community: ctx.primary, slug: "import-cloud"}
    }

    index = References.index(pages, trees)

    items =
      for content <- dataset["contents"] do
        name = content["contentKey"]
        source = Enum.find(pages, &(&1["contentKey"] == name))["sourceCollectionKey"]

        body =
          Enum.map(bodies[name], fn
            %{"type" => "img"} = image ->
              image |> Map.delete("assetKey") |> Map.put("assetPublicRef", ref)

            paragraph ->
              update_in(paragraph["children"], fn children ->
                Enum.map(children, fn
                  %{"target" => target} = link ->
                    {:ok, href} = References.resolve(target, source, index)
                    link |> Map.delete("target") |> Map.put("url", href)

                  text ->
                    text
                end)
              end)
          end)

        bag = body |> Jason.encode!() |> mock_body_bag() |> Jason.encode!() |> Jason.decode!()
        %{content_key: name, source_digest: content["sourceDigest"], body_bag: bag}
      end

    batch = Map.put(key, :items, items)
    input = Map.put(batch, :request_bytes, byte_size(Jason.encode!(batch)))
    assert {:ok, %{counts: %{"ready" => 3}}} = Staging.stage(FlowHelpers.principal(), input)

    assert {:ok, failed} =
             Units.exhaust(
               Map.drop(key, [:dataset_digest, :plan_digest]),
               "import_workflow_failed"
             )

    assert {:ok, _} =
             Jobs.retry(
               ctx.primary,
               job.hash_id,
               ctx.actor,
               Ecto.UUID.generate(),
               failed.retry_generation
             )

    retry = claim_unit(job, unit, 2)
    assert {:ok, %{pending_keys: []}} = Staging.resume(FlowHelpers.principal(), retry)
    assert {:ok, receipt} = CMS.DocTree.Workflows.Import.apply(FlowHelpers.principal(), retry)
    assert map_size(receipt["articles"]) == 3
    assert map_size(receipt["collections"]) == 2
    id = writer["plannedArticleId"]

    assert %Resource{status: :bound, article_id: ^id, public_ref: ^ref} =
             Repo.get!(Resource, resource.id)

    assert [%ArticleWorkingCopy{scope_type: :default} = work] =
             Repo.all_by(ArticleWorkingCopy, article_id: id)

    assert Repo.preload(work, :body).body.json =~ ref

    for page <- pages do
      collection = receipt["collections"][page["targetKey"]]["collectionId"]
      scope = [collection_id: collection, stage: :draft]
      node = Repo.get_by!(DocsTreeNode, [node_id: page["plannedNodeId"]] ++ scope)
      assert node.doc_id == page["plannedArticleId"]
      assert node.hidden == (page["contentKey"] == "setup" and page["targetKey"] == "desktop")
      assert node.unlisted == (page["contentKey"] == "setup" and page["targetKey"] == "cloud")

      href =
        "/#{ctx.primary.slug}/doc?collection=import-#{page["targetKey"]}&node=#{node.node_id}"

      if page["contentKey"] == "setup" do
        assert node.doc_id == id

        if page["targetKey"] == "desktop" do
          link = Repo.get_by!(DocsTreeNode, [type: :link] ++ scope)
          assert link.href == href
          refute link.unlisted

          siblings =
            Repo.all_by(DocsTreeNode, [parent_node_id: link.parent_node_id] ++ scope)
            |> Enum.sort_by(& &1.index)
            |> Enum.map(&{&1.type, &1.index})

          assert siblings == [group: 0, page: 1, link: 2]
        end
      else
        pin = Repo.get_by!(DocsTreeNode, [type: :pin] ++ scope)
        assert pin.href == href
        refute pin.unlisted
      end
    end

    assert {:ok, ^receipt} = CMS.DocTree.Workflows.Import.apply(FlowHelpers.principal(), retry)

    targets =
      for {key, target} <- receipt["collections"] do
        %{
          target_key: key,
          source_collection_keys: [key],
          existing_collection_id: target["collectionId"]
        }
      end

    original = FlowHelpers.review(ctx.primary, ctx.actor, dataset)
    renamed = Enum.map(targets, &%{&1 | target_key: "repeat-" <> &1.target_key})

    before_pins =
      Repo.all_by(DocsTreeNode, community_id: ctx.primary.id, stage: :draft, type: :pin)

    assert length(before_pins) == 2
    selected = FlowHelpers.select(ctx.primary, ctx.actor, original, renamed)
    assert selected.plan["conflicts"] == []
    assert Enum.all?(selected.plan["operations"], &(&1["operation"] == "skip"))
    apply_navigation_only(ctx, selected)

    after_pins =
      Repo.all_by(DocsTreeNode, community_id: ctx.primary.id, stage: :draft, type: :pin)

    assert Enum.sort_by(after_pins, & &1.id) == Enum.sort_by(before_pins, & &1.id)

    # 正文由本地编辑，来源只调整标题与同级顺序。
    desktop_id = receipt["collections"]["desktop"]["collectionId"]
    {:ok, site} = Collections.target(ctx.primary, desktop_id)
    intro = Enum.find(pages, &(&1["contentKey"] == "desktop-intro"))
    article_id = intro["plannedArticleId"]
    draft = Repo.all_by(DocsTreeNode, collection_id: desktop_id, stage: :draft)

    assert {:ok, local} =
             apply_unit(ctx, [{site, draft}], [content(site, article_id, "Local", :existing)])

    local_copy =
      Repo.get!(ArticleWorkingCopy, local.articles[article_id].id) |> Repo.preload(:body)

    before =
      Repo.get_by!(CMS.Import.Model.ContentMapping,
        collection_id: desktop_id,
        article_id: article_id
      )

    path = ["collections", Access.at(0), "tabs", Access.at(0), "groups", Access.at(0), "pages"]

    changed =
      update_in(dataset, path, fn [page, group, link] ->
        [link, group, %{page | "title" => "New intro"}]
      end)

    reviewed = FlowHelpers.review(ctx.primary, ctx.actor, changed)
    selected = FlowHelpers.select(ctx.primary, ctx.actor, reviewed, targets)
    assert selected.plan["conflicts"] == []
    update = Enum.find(selected.plan["operations"], &(&1["contentKey"] == "desktop-intro"))
    assert update["contentDecision"] == "keepLocal"
    assert update["navigationDecision"] == "update"
    apply_navigation_only(ctx, selected)

    page =
      Repo.get_by!(DocsTreeNode, collection_id: desktop_id, stage: :draft, doc_id: article_id)

    assert {page.title, page.index} == {"New intro", 2}

    assert Repo.get_by!(DocsTreeNode, collection_id: desktop_id, stage: :draft, type: :link).index ==
             1

    persisted = Repo.get!(ArticleWorkingCopy, local_copy.id) |> Repo.preload(:body)
    assert persisted.article_id == article_id
    assert persisted.revision == local_copy.revision
    assert persisted.body.json == local_copy.body.json
    assert persisted == local_copy
    after_update = Repo.get!(CMS.Import.Model.ContentMapping, before.id)

    assert after_update.baseline ==
             Map.put(before.baseline, "navigationDigest", update["navigationDigest"])

    reviewed = FlowHelpers.review(ctx.primary, ctx.actor, changed)
    repeated = FlowHelpers.select(ctx.primary, ctx.actor, reviewed, targets)
    assert repeated.plan["conflicts"] == []
    retained = Enum.find(repeated.plan["operations"], &(&1["contentKey"] == "desktop-intro"))
    assert retained["contentDecision"] == "keepLocal"
    assert retained["navigationDecision"] == "skip"
    assert Enum.all?(repeated.plan["operations"], &(&1["navigationDecision"] == "skip"))
  end

  defp apply_navigation_only(ctx, selected) do
    assert {:ok, _} =
             Confirmation.confirm(ctx.primary, selected.job_id, ctx.actor, %{
               command_id: Ecto.UUID.generate(),
               plan_revision: selected.plan_revision,
               decisions: []
             })

    job = Repo.get_by!(Job, hash_id: selected.job_id)

    for unit <- selected.plan["units"] do
      key = claim_unit(job, unit, 1)
      assert {:ok, receipt} = CMS.DocTree.Workflows.Import.apply(FlowHelpers.principal(), key)
      assert receipt["articles"] == %{}
    end
  end

  defp claim_unit(job, unit, number) do
    attempt = Repo.get_by!(Attempt, job_id: job.id, unit_id: unit["unitId"], attempt: number)

    key = %{
      job_id: job.hash_id,
      phase: "apply",
      plan_revision: job.plan_revision,
      unit_id: attempt.unit_id,
      attempt: number
    }

    input = Map.put(key, :instance_id, Dispatch.instance_id(key))
    assert {:ok, %{claimed: true} = result} = CMS.claim_doc_import(FlowHelpers.principal(), input)
    Map.merge(input, Map.take(result, [:dataset_digest, :plan_digest]))
  end

  defp shared_dataset do
    root = Path.expand("../../../../../../docs/import/m3-0/a/B", __DIR__)
    manifest = Jason.decode!(File.read!(Path.join(root, "manifest.json")))
    paths = ["manifest.json" | Enum.map(manifest["contents"] ++ manifest["assets"], & &1["path"])]
    files = Map.new(paths, &{&1, File.read!(Path.join(root, &1))})
    assert {:ok, package} = CMS.Import.NativePackage.validate(files)

    contents =
      for entry <- manifest["contents"] do
        key = entry["contentKey"]
        body = package.bodies[key]

        links =
          for paragraph <- body, child <- paragraph["children"] || [], child["type"] == "a" do
            target = child["target"]

            content =
              target["contentKey"] ||
                package.pages[{target["sourceCollectionKey"], target["nodeKey"]}]

            Map.put(target, "contentKey", content)
          end

        %{
          "contentKey" => key,
          "bodyRef" => entry["path"],
          "title" => key,
          "sourceDigest" => entry["digest"],
          "normalizedContentDigest" => entry["digest"],
          "links" => links,
          "assetKeys" => for(%{"assetKey" => asset} <- body, do: asset)
        }
      end

    dataset = %{
      FlowHelpers.dataset()
      | "contents" => contents,
        "assets" => manifest["assets"],
        "collections" => manifest["collections"]
    }

    {dataset, package.bodies, files["assets/setup.png"]}
  end

  test "两个集合共享一个新正文，只写草稿树和一个 D", ctx do
    id = Ecto.UUID.generate()
    content = content(ctx.primary, id, "Shared", nil)
    targets = [{ctx.primary, nodes(id)}, {ctx.cloud, nodes(id)}]

    assert {:ok, result} = apply_unit(ctx, targets, [content])
    assert map_size(result.articles) == 1
    assert map_size(result.collections) == 2

    assert [%ArticleWorkingCopy{scope_type: :default}] =
             Repo.all_by(ArticleWorkingCopy, article_id: id)

    assert Repo.get(ArticlePublic, id) == nil
    assert Repo.all_by(DocsQueueArticle, article_id: id) == []

    for site <- [ctx.primary, ctx.cloud] do
      assert [%DocsTreeNode{stage: :draft}] =
               Repo.all_by(DocsTreeNode, collection_id: site.docs_collection_id, doc_id: id)

      assert {:ok, queue} = Queue.read(site)
      assert queue.queue_revision == 0
      assert queue.public_release_id == nil
    end
  end

  test "第二篇正文写入失败时第一篇与两个目标一起回滚", ctx do
    [first, second] = Enum.sort([Ecto.UUID.generate(), Ecto.UUID.generate()])
    targets = [{ctx.primary, nodes(first)}, {ctx.cloud, nodes(second)}]
    invalid = %{content(ctx.cloud, second, "Second", nil) | state: :invalid}

    assert {:error, :invalid_doc_identity} =
             apply_unit(ctx, targets, [content(ctx.primary, first, "First", nil), invalid])

    for id <- [first, second] do
      assert Repo.get(Article, id) == nil
      assert Repo.all_by(ArticleWorkingCopy, article_id: id) == []
      assert Repo.all_by(DocsTreeNode, doc_id: id) == []
    end
  end

  test "导入更新 D 保留旧 Q 和 P，随后发布旧 Q 仍保留新 D", ctx do
    id = Ecto.UUID.generate()
    targets = [{ctx.primary, nodes(id)}]
    assert {:ok, first} = apply_unit(ctx, targets, [content(ctx.primary, id, "Original", nil)])
    assert {:ok, queue} = Queue.read(ctx.primary)

    assert {:ok, _} =
             Enqueue.execute(
               ctx.primary,
               queue.queue_revision,
               [%{article_id: id, default_revision: first.articles[id].revision}],
               ctx.actor,
               Ecto.UUID.generate()
             )

    assert {:ok, pending} = Queue.read(ctx.primary)
    member = Repo.get_by!(DocsQueueArticle, queue_id: pending.id, article_id: id)
    copy = Repo.get!(ArticleWorkingCopy, member.working_copy_id)
    public = Repo.get(ArticlePublic, id)

    assert {:ok, updated} =
             apply_unit(ctx, targets, [content(ctx.primary, id, "New draft", :existing)])

    assert Repo.get(ArticlePublic, id) == public
    assert Repo.get!(ArticleWorkingCopy, copy.id) == copy
    assert Repo.get_by!(DocsQueueArticle, queue_id: pending.id, article_id: id) == member
    assert {:ok, unchanged} = Queue.read(ctx.primary)
    assert unchanged.queue_revision == pending.queue_revision
    assert unchanged.public_release_id == pending.public_release_id

    assert {:ok, _} =
             ReleaseQueue.execute(
               ctx.primary,
               pending.queue_revision,
               ctx.actor,
               Ecto.UUID.generate()
             )

    snapshot = Repo.get!(ArticleSnapshot, Repo.get!(ArticlePublic, id).snapshot_id)
    assert snapshot.source_working_copy_id == copy.id
    assert snapshot.title == "Original"
    assert Repo.get!(ArticleWorkingCopy, updated.articles[id].id).title == "New draft"
  end

  defp apply_unit(ctx, targets, contents) do
    Repo.transact_result(fn ->
      targets =
        targets
        |> Enum.sort_by(fn {site, _} -> site.docs_collection_id end)
        |> Enum.map(fn {site, nodes} ->
          {:ok, queue} = Queue.lock_or_create(site)
          %{community: site, queue: queue, rows: WorkspacePersist.lock_nodes(site), nodes: nodes}
        end)

      ids = Enum.map(contents, & &1.article_id)
      {:ok, :pass} = MutationLock.admit(ids, [ctx.primary.id], :exclusive)
      existing = for %{state: :existing, article_id: id} <- contents, do: id
      {:ok, :pass} = MutationLock.lock_article_rows(existing)

      contents =
        Enum.map(contents, fn
          %{state: :existing} = item ->
            {:ok, state} = DefaultCopy.load(item.community, item.article_id)
            %{item | state: state}

          item ->
            item
        end)

      UnitWriter.run(ctx.job, ctx.actor, Ecto.UUID.generate(), %{
        targets: targets,
        contents: contents,
        mappings: []
      })
    end)
  end

  defp content(site, id, title, state) do
    attrs = %{title: title, body_bag: mock_body_bag(mock_rich_text(title))}
    %{community: site, article_id: id, attrs: attrs, state: state, asset_keys: []}
  end

  defp nodes(id) do
    base = %{
      index: 0,
      hidden: false,
      unlisted: false,
      badge: nil,
      marker: nil,
      href: nil,
      doc_id: nil
    }

    [
      Map.merge(base, %{type: :tab, node_id: "tab", parent_node_id: nil, title: "Docs"}),
      Map.merge(base, %{type: :group, node_id: "group", parent_node_id: "tab", title: "Guide"}),
      Map.merge(base, %{
        type: :page,
        node_id: "page",
        parent_node_id: "group",
        title: "Article",
        doc_id: id
      })
    ]
  end
end
