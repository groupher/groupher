defmodule GroupherServer.CMS.Import.ExportTest do
  use GroupherServer.TestMate, async: false

  @moduletag sandbox_isolation: "REPEATABLE READ"

  alias CMS.Articles.CoAuthors.Commands.{CreateRequest, DecideRequest, RemoveMember}
  alias CMS.Docs.Collections
  alias CMS.Import.{Export, NativePackage}
  alias CMS.Import.Export.{Navigation, Projection}
  alias CMS.Model.{Article, ArticlePublicBody, DocsTreeNode}
  alias GroupherServerWeb.Endpoint

  setup do
    {site, doc, _, owner} = mock_article(:doc)

    input = %{
      collection_ids: [site.docs_collection_id],
      scope: "public",
      format: "native",
      exclude_external: false
    }

    %{site: site, doc: doc, owner: owner, input: input}
  end

  test "公开包绑定操作者及集合，正文来自当前 PublicBody", ctx do
    assert {:ok, %{token: token, page_count: 1, content_count: 1, blockers: []}} =
             Export.prepare(ctx.site, ctx.owner, ctx.input)

    assert {:ok, %{files: files}} = Export.package(ctx.site, ctx.owner, token)
    assert {:ok, package} = NativePackage.validate(files)
    assert package.manifest["scope"] == "public"
    assert [body] = Map.values(package.bodies)
    public = Repo.get!(ArticlePublicBody, ctx.doc.id)
    assert body == Jason.decode!(public.json)
    refute String.contains?(files["manifest.json"], ctx.doc.id)
    refute String.contains?(files["manifest.json"], ctx.site.docs_collection_id)

    {:ok, stranger} = db_insert(:user)
    assert {:error, :export_forbidden} = Export.package(ctx.site, stranger, token)
    assert {:error, :export_forbidden} = Export.authorize_download(ctx.site, stranger, token)

    assert {:error, :export_forbidden} =
             Export.authorize_download(ctx.site, ctx.owner, token <> "x")

    assert {:ok, :pass} = Export.authorize_download(ctx.site, ctx.owner, token)
  end

  test "Markdown 预览始终附带转换损失报告", ctx do
    assert {:ok, %{token: token, losses: [%{code: "markdown_fidelity", count: 1} | _]}} =
             Export.prepare(ctx.site, ctx.owner, %{ctx.input | format: "markdown"})

    assert {:ok, %{format: "markdown", losses: [_ | _]}} =
             Export.package(ctx.site, ctx.owner, token)
  end

  test "草稿修改使旧凭据失效，公开包保持原版本", ctx do
    assert {:ok, %{token: public}} = Export.prepare(ctx.site, ctx.owner, ctx.input)
    draft = %{ctx.input | scope: "draft"}
    assert {:ok, %{token: original}} = Export.prepare(ctx.site, ctx.owner, draft)

    assert {:ok, opened} =
             CMS.DocTree.Commands.BeginEdit.execute(
               ctx.site,
               ctx.doc.id,
               ctx.doc.snapshot_id,
               ctx.owner,
               Ecto.UUID.generate()
             )

    text = mock_rich_text("仅草稿可见", "第二段")
    attrs = %{title: "草稿", body_bag: mock_body_bag(text)}

    assert {:ok, _} =
             CMS.Articles.Commands.SaveWorkingCopy.execute(
               Repo.get!(Article, ctx.doc.id),
               ctx.site,
               opened.working_copy_id,
               attrs,
               opened.revision,
               ctx.owner,
               Ecto.UUID.generate()
             )

    assert {:error, :export_stale} = Export.package(ctx.site, ctx.owner, original)
    assert {:ok, :pass} = Export.authorize_download(ctx.site, ctx.owner, public)
    assert {:ok, %{token: token}} = Export.prepare(ctx.site, ctx.owner, draft)
    assert {:ok, %{files: files}} = Export.package(ctx.site, ctx.owner, token)
    assert {:ok, package} = NativePackage.validate(files)
    assert Map.values(package.bodies) == [Jason.decode!(text)]
    {:ok, stranger} = db_insert(:user)
    assert {:error, :export_forbidden} = Export.prepare(ctx.site, stranger, draft)
  end

  test "共享正文的隐藏与未列出标志独立，单独修改未列出标志使凭据失效", ctx do
    {:ok, cloud} = Collections.create(ctx.site, %{title: "Cloud", slug: "cloud"})
    page = mirror(cloud, ctx.doc.id)

    primary =
      Repo.get_by!(DocsTreeNode,
        collection_id: ctx.site.docs_collection_id,
        stage: :public,
        type: :page
      )

    Repo.update!(Ecto.Changeset.change(primary, hidden: true))
    page = Repo.update!(Ecto.Changeset.change(page, unlisted: true))

    input = %{ctx.input | collection_ids: [ctx.site.docs_collection_id, cloud.docs_collection_id]}

    assert {:ok, %{token: token, page_count: 2, content_count: 1}} =
             Export.prepare(ctx.site, ctx.owner, input)

    assert {:ok, %{files: files}} = Export.package(ctx.site, ctx.owner, token)
    assert {:ok, package} = NativePackage.validate(files)

    flags =
      for collection <- package.manifest["collections"],
          tab <- collection["tabs"],
          group <- tab["groups"],
          node <- group["pages"],
          into: %{} do
        {collection["slug"], {node["hidden"], node["unlisted"]}}
      end

    primary_slug = Repo.get!(CMS.Model.DocsCollection, ctx.site.docs_collection_id).slug
    assert flags == %{primary_slug => {true, false}, "cloud" => {false, true}}
    Repo.update!(Ecto.Changeset.change(page, unlisted: false))
    assert {:error, :export_stale} = Export.authorize_download(ctx.site, ctx.owner, token)
  end

  test "集合外依赖须显式排除，合并共享正文后保留导航锚点", ctx do
    {:ok, cloud} = Collections.create(ctx.site, %{title: "Cloud", slug: "cloud"})
    page = mirror(cloud, ctx.doc.id)
    page = Repo.update!(Ecto.Changeset.change(page, unlisted: true))

    group =
      Repo.get_by!(DocsTreeNode,
        collection_id: ctx.site.docs_collection_id,
        type: :group,
        stage: :public
      )

    href = "/#{ctx.site.slug}/doc?collection=cloud&node=#{page.node_id}#%E5%AE%89%E8%A3%85"

    attrs = %{
      community_id: ctx.site.id,
      collection_id: ctx.site.docs_collection_id,
      stage: :public,
      type: :link,
      title: "安装",
      index: 1,
      href: href,
      parent_node_id: group.node_id,
      node_id: Ecto.UUID.generate()
    }

    Repo.insert!(DocsTreeNode.changeset(%DocsTreeNode{}, attrs))

    assert {:ok, %{token: nil, dependencies: [%{code: "external_dependency", count: 1}]}} =
             Export.prepare(ctx.site, ctx.owner, ctx.input)

    assert {:ok, %{token: token, losses: [%{code: "external_excluded", count: 1}]}} =
             Export.prepare(ctx.site, ctx.owner, %{ctx.input | exclude_external: true})

    assert {:ok, _} = Export.package(ctx.site, ctx.owner, token)

    both = %{ctx.input | collection_ids: [ctx.site.docs_collection_id, cloud.docs_collection_id]}

    assert {:ok, %{token: token, page_count: 2, content_count: 1}} =
             Export.prepare(ctx.site, ctx.owner, both)

    assert {:ok, %{files: files}} = Export.package(ctx.site, ctx.owner, token)
    assert {:ok, package} = NativePackage.validate(files)
    assert map_size(package.bodies) == 1
    assert map_size(package.pages) == 2
    primary = Enum.find(package.manifest["collections"], &(&1["slug"] != "cloud"))
    [tab] = primary["tabs"]
    [group] = tab["groups"]

    assert [_, %{"type" => "link", "anchor" => "%E5%AE%89%E8%A3%85", "target" => target}] =
             group["pages"]

    assert target["sourceCollectionKey"] == Projection.key(:collection, cloud.docs_collection_id)
    Repo.delete!(page)
    assert {:error, :export_stale} = Export.authorize_download(ctx.site, ctx.owner, token)
  end

  test "同一共同作者在打包后被撤权，交付前拒绝", ctx do
    article = Repo.get!(Article, ctx.doc.id) |> Repo.preload(:author)
    {:ok, reader} = db_insert(:user)
    permissions = %{"article.read_draft" => true, "article.update" => true}

    assert {:ok, request} =
             CreateRequest.execute(
               article,
               reader,
               :invite,
               permissions,
               ctx.owner,
               Ecto.UUID.generate()
             )

    assert {:ok, {_, member}} =
             DecideRequest.execute(
               article,
               request.id,
               request.revision,
               :accept,
               permissions,
               reader,
               Ecto.UUID.generate()
             )

    assert {:ok, %{token: token}} =
             Export.prepare(ctx.site, reader, %{ctx.input | scope: "draft"})

    assert {:ok, %{files: _}} = Export.package(ctx.site, reader, token)

    assert {:ok, _} =
             RemoveMember.execute(
               article,
               member.id,
               member.revision,
               ctx.owner,
               Ecto.UUID.generate()
             )

    assert {:error, :export_forbidden} = Export.authorize_download(ctx.site, reader, token)
    assert {:error, :export_forbidden} = Export.package(ctx.site, reader, token)
  end

  test "正文稳定地址按集合和节点重建，锚点不参与目标身份", ctx do
    page =
      Repo.get_by!(DocsTreeNode,
        collection_id: ctx.site.docs_collection_id,
        stage: :public,
        type: :page
      )

    collection = Repo.get!(CMS.Model.DocsCollection, ctx.site.docs_collection_id)
    query = URI.encode_query([{"collection", collection.slug}, {"node", page.node_id}], :rfc3986)
    href = "/#{ctx.site.slug}/doc?#{query}#install"
    link = %{"type" => "a", "url" => href, "children" => [%{"text" => "安装"}]}
    json = Jason.encode!([%{"type" => "p", "children" => [link]}])
    doc = %{json: json, inner_id: ctx.doc.inner_id}
    tree = %{collection: collection, nodes: [page]}
    snapshot = %{site: ctx.site, trees: [tree], images: %{}, documents: %{ctx.doc.id => doc}}
    positions = CMS.Import.Export.Navigation.positions(snapshot)
    state = %{snapshot: snapshot, positions: positions, counts: %{}, exclude: false}

    assert {{_, bytes}, _} = CMS.Import.Export.Plate.content({ctx.doc.id, doc}, state)

    assert [%{"children" => [%{"anchor" => "install", "target" => target} = node]}] =
             Jason.decode!(bytes)

    refute Map.has_key?(node, "url")
    assert target == hd(positions).target
  end

  test "详情地址按文章、集合和节点定位未列出的镜像，保留锚点" do
    desktop = %{id: Ecto.UUID.generate(), slug: "desktop"}
    cloud = %{id: Ecto.UUID.generate(), slug: "cloud"}
    article = Ecto.UUID.generate()
    page = %{type: :page, doc_id: article, node_id: "intro", unlisted: false}
    mirror = %{page | node_id: "setup", unlisted: true}

    snapshot = %{
      site: %{slug: "home"},
      documents: %{article => %{inner_id: 23}},
      trees: [%{collection: desktop, nodes: [page]}, %{collection: cloud, nodes: [mirror]}]
    }

    positions = Navigation.positions(snapshot)
    [local, remote] = positions
    state = %{snapshot: snapshot, positions: positions}

    queries = [
      "collection=cloud&node=setup",
      "node=setup&collection=cloud",
      "collection=cloud&amp;node=setup",
      "collection=cloud&amp;amp;node=setup"
    ]

    for query <- queries do
      assert {:ok, target, "steps"} =
               Navigation.resolve("/home/doc/23/setup?#{query}#steps", state, desktop)

      assert target == remote.target
      refute target == local.target
    end

    assert :external =
             Navigation.resolve("/home/doc/23/setup?collection=cloud&node=intro", state, desktop)

    assert :external =
             Navigation.resolve("/home/doc/24/setup?collection=cloud&node=setup", state, desktop)

    duplicate = "/home/doc/23/setup?collection=cloud&node=setup&node=intro"
    assert :unsupported = Navigation.resolve(duplicate, state, desktop)
  end

  test "无效选择与过期凭据均拒绝", ctx do
    for ids <- [[], ["bad"], List.duplicate(ctx.site.docs_collection_id, 2)] do
      assert {:error, :import_input_invalid} =
               Export.prepare(ctx.site, ctx.owner, %{ctx.input | collection_ids: ids})
    end

    proof = %{community_id: ctx.site.id, actor_id: ctx.owner.id, expires: 0}
    token = Phoenix.Token.encrypt(Endpoint, "docs-export-v2", proof)
    assert {:error, :export_expired} = Export.package(ctx.site, ctx.owner, token)
  end

  defp mirror(site, article_id) do
    Enum.reduce([:tab, :group, :page], nil, fn type, parent ->
      attrs = %{
        community_id: site.id,
        collection_id: site.docs_collection_id,
        stage: :public,
        node_id: Ecto.UUID.generate(),
        parent_node_id: parent && parent.node_id,
        type: type,
        title: "Cloud",
        index: 0,
        doc_id: if(type == :page, do: article_id)
      }

      Repo.insert!(DocsTreeNode.changeset(%DocsTreeNode{}, attrs))
    end)
  end
end
