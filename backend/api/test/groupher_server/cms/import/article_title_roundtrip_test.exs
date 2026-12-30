defmodule GroupherServer.CMS.Import.ArticleTitleRoundtripTest do
  @moduledoc "验证文章标题与位置标题的独立性，防止重导覆盖本地修改。"
  use GroupherServer.TestMate, async: false

  import GroupherServer.CMS.Import.FlowHelpers
  alias CMS.DocTree.Commands.{BeginEdit, CreateWorkspaceNode, Enqueue, ReleaseQueue}
  alias CMS.DocTree.Publish.Queue
  alias CMS.Import.{Datasets, Dispatch, NativePackage, Staging}
  alias CMS.Import.Model.ContentMapping
  alias CMS.Model.{ArticlePublic, ArticleWorkingCopy, DocsTreeNode}

  setup do
    secret()
    {:ok, actor} = db_insert(:user)
    {:ok, community} = mock_community(actor)
    {:ok, site} = CMS.Docs.Collections.ensure_default(community)

    simu_conn(:user, actor,
      passport: %{
        global: %{is_root: false, permissions: %{}},
        communities: %{
          site.slug => %{permissions: %{"doc.import" => true, "doc.queue.configure" => true}}
        },
        community_permissions: %{}
      }
    )

    %{actor: actor, site: site}
  end

  test "仅本地标题变化时保留文章，来源再改正文须先明确决策", ctx do
    original = source("Title", "Original")
    apply_plan(ctx, preview(ctx, original), "Original")
    local = rename(ctx, "Local title")
    assert page(preview(ctx, original))["contentDecision"] == "keepLocal"
    changed = preview(ctx, source("Title", "Changed"))
    assert_divergent(changed, "Title", "Original", "Changed")
    assert {:error, :import_job_not_ready} = confirm(ctx, changed)
    assert Repo.get!(ArticleWorkingCopy, local.id) == local
  end

  test "双方改标题须确认，来源单改标题或正文都能独立更新", ctx do
    apply_plan(ctx, preview(ctx, source("Title", "Original")), "Original")
    apply_plan(ctx, preview(ctx, source("Source title", "Original")), "Original")
    assert draft(ctx).title == "Source title"
    apply_plan(ctx, preview(ctx, source("Source title", "Changed")), "Changed")
    assert draft(ctx).title == "Source title"
    assert CMS.Articles.Body.document(draft(ctx)).plain_text == "Changed"
    local = rename(ctx, "Local title")
    changed = preview(ctx, source("Other title", "Changed"))
    assert_divergent(changed, "Source title", "Changed", "Changed")
    assert {:error, :import_job_not_ready} = confirm(ctx, changed)
    assert Repo.get!(ArticleWorkingCopy, local.id) == local
  end

  for length <- [85, 86, 100] do
    test "原生 v2 保留 #{length} 个中文字符的正文与导航标题，重导无变更", ctx do
      transport()
      title = String.duplicate("文", unquote(length))
      {:ok, cloud} = CMS.Docs.Collections.create(ctx.site, %{slug: "cloud", title: "Cloud"})

      targets =
        for {key, site} <- [{"desktop", ctx.site}, {"cloud", cloud}] do
          %{
            target_key: key,
            existing_collection_id: site.docs_collection_id,
            source_collection_keys: [key]
          }
        end

      share =
        for key <- ~w(desktop cloud) do
          %{target_key: key, content_key: "intro", action: "share"}
        end

      first = native(ctx, targets, title, "Original", share)
      apply_plan(ctx, first, "Original", share)
      work = draft(ctx)
      assert work.title == title

      assert Repo.get_by!(DocsTreeNode,
               collection_id: ctx.site.docs_collection_id,
               stage: :draft,
               type: :page,
               doc_id: work.article_id
             ).title == title

      repeat = native(ctx, targets, title, "Original", [])
      assert repeat.plan["conflicts"] == []
      assert Enum.all?(repeat.plan["operations"], &(&1["operation"] == "skip"))
    end
  end

  test "原生 v2 共享正文重导，首个导航标题变化不能改写已有文章标题", ctx do
    transport()
    {:ok, cloud} = CMS.Docs.Collections.create(ctx.site, %{slug: "cloud", title: "Cloud"})

    targets =
      for {key, site} <- [{"desktop", ctx.site}, {"cloud", cloud}] do
        %{
          target_key: key,
          existing_collection_id: site.docs_collection_id,
          source_collection_keys: [key]
        }
      end

    share =
      for key <- ~w(desktop cloud), do: %{target_key: key, content_key: "intro", action: "share"}

    first = native(ctx, targets, "Desktop", "Original", share)
    apply_plan(ctx, first, "Original", share)
    local = rename(ctx, "Independent article title")

    choices =
      for key <- ~w(desktop cloud),
          do: %{target_key: key, content_key: "intro", action: "useSource"}

    changed = native(ctx, targets, "Desktop v2", "Changed", choices)
    apply_plan(ctx, changed, "Changed", choices)
    assert draft(ctx).title == local.title
    assert CMS.Articles.Body.document(draft(ctx)).plain_text == "Changed"

    assert Repo.get_by!(ContentMapping, collection_id: cloud.docs_collection_id).article_id ==
             local.article_id

    for {site, title} <- [{ctx.site, "Desktop v2"}, {cloud, "Cloud guide"}] do
      assert Repo.get_by!(DocsTreeNode,
               collection_id: site.docs_collection_id,
               stage: :draft,
               type: :page,
               doc_id: local.article_id
             ).title == title
    end

    repeat = native(ctx, targets, "Desktop v2", "Changed", [])
    assert repeat.plan["conflicts"] == []
    assert Enum.all?(repeat.plan["operations"], &(&1["operation"] == "skip"))
  end

  for phase <- [:confirm, :apply] do
    test "共享位置在#{phase}前切换公开头，即使 D 未变也拒绝旧计划", ctx do
      apply_plan(ctx, preview(ctx, source("Title", "V1")), "V1")
      work = draft(ctx)
      id = work.article_id
      enqueue(ctx, ctx.site, work)
      release(ctx, ctx.site)
      v1 = Repo.get!(ArticlePublic, id)
      assert v1.plain_text == "V1"
      {:ok, peer} = CMS.Docs.Collections.create(ctx.site, %{slug: "cloud", title: "Cloud"})
      {:ok, queue} = Queue.read(peer)

      {:ok, tab} =
        CreateWorkspaceNode.execute(
          peer,
          queue.tree_lock_version,
          %{type: :tab, title: "Docs"},
          ctx.actor,
          Ecto.UUID.generate()
        )

      {:ok, group} =
        CreateWorkspaceNode.execute(
          peer,
          tab.tree_revision,
          %{type: :group, title: "Guide", parent_node_id: tab.node_id},
          ctx.actor,
          Ecto.UUID.generate()
        )

      attrs = %{
        article_id: id,
        source_community: ctx.site.slug,
        source_collection_id: ctx.site.docs_collection_id,
        parent_node_id: group.node_id
      }

      assert {:ok, _} =
               CMS.Docs.Commands.MirrorPage.execute(
                 peer,
                 group.tree_revision,
                 attrs,
                 ctx.actor,
                 Ecto.UUID.generate()
               )

      release(ctx, peer)
      assert Repo.get!(ArticlePublic, id).snapshot_id == v1.snapshot_id

      assert {:ok, opened} =
               BeginEdit.execute(peer, id, v1.snapshot_id, ctx.actor, Ecto.UUID.generate())

      edit(ctx, peer, Repo.get!(ArticleWorkingCopy, opened.working_copy_id), "V2")
      enqueue(ctx, peer, draft(ctx))
      edit(ctx, peer, draft(ctx), "V3")
      v3 = draft(ctx)
      mapping = Repo.get_by!(ContentMapping, collection_id: ctx.site.docs_collection_id)
      reviewed = review(ctx.site, ctx.actor, source("Title", "V4"))
      choices = [%{target_key: "desktop", content_key: "intro", action: "useSource"}]
      selected = select(ctx.site, ctx.actor, reviewed, [target(ctx.site)], choices)
      assert selected.plan["conflicts"] == []
      assert page(selected)["contentDecision"] == "update"
      plan = frozen(selected)
      binding = Enum.find(Jason.decode!(plan.payload)["bindings"], &(&1["articleId"] == id))
      assert binding["local"]["publicSnapshotId"] == v1.snapshot_id
      assert binding["local"]["contentVersionRef"] == "#{v3.id}:#{v3.revision}"
      key = if unquote(phase) == :apply, do: stage_plan(ctx, selected, "V4", choices)
      release(ctx, peer)
      v2 = Repo.get!(ArticlePublic, id)
      assert v2.snapshot_id != v1.snapshot_id and v2.plain_text == "V2"
      assert draft(ctx) == v3
      assert CMS.Articles.Body.document(v3).plain_text == "V3"

      if unquote(phase) == :confirm do
        assert {:error, :import_intent_conflict} = confirm(ctx, selected, choices)
      else
        assert {:error, :import_intent_conflict} =
                 CMS.DocTree.Workflows.Import.apply(principal(), key)
      end

      assert draft(ctx) == v3
      assert Repo.get!(ContentMapping, mapping.id) == mapping
      assert Repo.get!(ArticlePublic, id) == v2
    end
  end

  defp edit(ctx, site, work, text) do
    assert {:ok, _} =
             CMS.Articles.Commands.SaveWorkingCopy.execute(
               Repo.get!(Article, work.article_id),
               site,
               work.id,
               %{body_bag: bag(text)},
               work.revision,
               ctx.actor,
               Ecto.UUID.generate()
             )
  end

  defp enqueue(ctx, site, work) do
    {:ok, queue} = Queue.read(site)
    entries = [%{article_id: work.article_id, default_revision: work.revision}]

    assert {:ok, _} =
             Enqueue.execute(site, queue.queue_revision, entries, ctx.actor, Ecto.UUID.generate())
  end

  defp release(ctx, site) do
    {:ok, queue} = Queue.read(site)
    {:ok, impact} = CMS.Docs.Impact.preview(site, ctx.actor)

    assert {:ok, _} =
             ReleaseQueue.execute(
               site,
               queue.queue_revision,
               ctx.actor,
               Ecto.UUID.generate(),
               impact.token
             )
  end

  defp source(title, text) do
    data = dataset()
    [content] = data["contents"]

    content = %{
      content
      | "title" => title,
        "normalizedContentDigest" => Datasets.digest(bag(text)["json"])
    }

    Map.put(data, "contents", [content])
  end

  defp preview(ctx, data) do
    reviewed = review(ctx.site, ctx.actor, data)
    select(ctx.site, ctx.actor, reviewed, [target(ctx.site)])
  end

  defp assert_divergent(job, baseline_title, baseline_body, source_body) do
    operation = page(job)
    assert operation["operation"] == "conflict"
    assert operation["contentDecision"] == "conflict"

    assert [
             %{
               "code" => "divergentChanges",
               "targetKey" => "desktop",
               "sourceCollectionKey" => "manual",
               "nodeKey" => "intro",
               "contentKey" => "intro"
             }
           ] =
             job.plan["conflicts"]

    plan = frozen(job)

    [binding] =
      Enum.filter(Jason.decode!(plan.payload)["bindings"], &(&1["contentKey"] == "intro"))

    assert binding["base"]["sourceTitle"] == baseline_title
    assert binding["local"]["title"] == "Local title"
    baseline_digest = Datasets.digest(bag(baseline_body)["json"])

    assert operation["comparison"]["body"] == %{
             "base" => baseline_digest,
             "local" => baseline_digest,
             "source" => Datasets.digest(bag(source_body)["json"])
           }
  end

  defp page(job), do: Enum.find(job.plan["operations"], &(&1["nodeType"] == "page"))

  defp draft(ctx) do
    mapping = Repo.get_by!(ContentMapping, collection_id: ctx.site.docs_collection_id)
    Repo.get_by!(ArticleWorkingCopy, article_id: mapping.article_id, scope_type: :default)
  end

  defp rename(ctx, title) do
    work = draft(ctx)

    assert {:ok, _} =
             CMS.Articles.Commands.SaveWorkingCopy.execute(
               Repo.get!(Article, work.article_id),
               ctx.site,
               work.id,
               %{title: title},
               work.revision,
               ctx.actor,
               Ecto.UUID.generate()
             )

    draft(ctx)
  end

  defp confirm(ctx, job, decisions \\ []) do
    input = %{
      command_id: Ecto.UUID.generate(),
      plan_revision: job.plan_revision,
      decisions: decisions
    }

    CMS.confirm_doc_import(ctx.site, job.job_id, ctx.actor, input)
  end

  defp apply_plan(ctx, job, text, decisions \\ []) do
    key = stage_plan(ctx, job, text, decisions)
    assert {:ok, result} = CMS.DocTree.Workflows.Import.apply(principal(), key)
    assert {:ok, ^result} = CMS.DocTree.Workflows.Import.apply(principal(), key)
    assert map_size(result["articles"]) == 1
  end

  defp stage_plan(ctx, job, text, decisions) do
    assert job.plan["conflicts"] == []
    assert {:ok, current} = confirm(ctx, job, decisions)
    assert [unit] = current.plan["units"]
    id = unit["unitId"]
    rev = current.plan_revision

    key = %{
      job_id: current.job_id,
      phase: "apply",
      attempt: 1,
      plan_revision: rev,
      unit_id: id,
      instance_id: "import-#{current.job_id}-apply-1-#{rev}-#{id}"
    }

    assert {:ok, claim} = CMS.claim_doc_import(principal(), key)
    key = Map.merge(key, Map.take(claim, [:dataset_digest, :plan_digest]))
    assert {:ok, %{pending_keys: ["intro"]}} = Staging.resume(principal(), key)

    digest =
      if length(current.plan["targets"]) == 2,
        do: Datasets.digest(bag(text)["json"]),
        else: Datasets.digest("intro")

    items = [%{content_key: "intro", source_digest: digest, body_bag: bag(text)}]

    assert {:ok, _} =
             Staging.stage(
               principal(),
               Map.merge(key, %{items: items, request_bytes: byte_size(Jason.encode!(items))})
             )

    key
  end

  defp native(ctx, targets, title, text, decisions) do
    body = bag(text)["json"]

    collections =
      for {key, label} <- [{"desktop", title}, {"cloud", "Cloud guide"}] do
        page = %{
          "type" => "page",
          "nodeKey" => "intro",
          "contentKey" => "intro",
          "title" => label
        }

        group = %{"nodeKey" => "group", "title" => "Guide", "pages" => [page]}
        tab = %{"nodeKey" => "tab", "title" => "Docs", "groups" => [group]}

        %{
          "sourceCollectionKey" => key,
          "title" => key,
          "slug" => key,
          "tabs" => [tab],
          "pins" => []
        }
      end

    raw = %{
      "version" => 2,
      "scope" => "draft",
      "sourceKey" => "manual",
      "assets" => [],
      "collections" => collections,
      "contents" => [
        %{
          "contentKey" => "intro",
          "path" => "intro.json",
          "codec" => "plate-v1",
          "digest" => Datasets.digest(body)
        }
      ]
    }

    files = %{"manifest.json" => Jason.encode!(raw), "intro.json" => body}
    assert {:ok, package} = NativePackage.validate(files)
    assert map_size(package.pages) == 2

    assert {:ok, {_, zip}} =
             :zip.create(
               ~c"docs.zip",
               Enum.map(files, fn {path, bytes} -> {String.to_charlist(path), bytes} end),
               [:memory]
             )

    digest = Datasets.digest(zip)
    ref = "import/uploads/#{Ecto.UUID.generate()}.zip"
    expiry = DateTime.utc_now(:second) |> DateTime.add(600) |> DateTime.to_iso8601()
    fields = ["archive", ctx.site.id, ctx.actor.id, "manual", ref, digest, expiry]

    proof =
      :crypto.mac(
        :hmac,
        :sha256,
        System.fetch_env!("IMPORT_COMPLETION_SECRET"),
        Jason.encode!(fields)
      )
      |> Base.encode16(case: :lower)

    upload = %{
      community_id: ctx.site.id,
      actor_id: ctx.actor.id,
      source_key: "manual",
      artifact_ref: ref,
      digest: digest,
      expires_at: expiry,
      proof: proof
    }

    assert {:ok, _} = CMS.register_doc_import_archive(principal(), upload)

    input = %{
      command_id: Ecto.UUID.generate(),
      source: %{platform: "archive", source_key: "manual", artifact_ref: ref}
    }

    assert {:ok, job} = CMS.start_doc_import(ctx.site, ctx.actor, input)

    # Worker 的原生清单仅以首个位置标题填充 Dataset。原生正文条目没有 title。
    data =
      dataset()
      |> Map.merge(%{
        "source" => %{"platform" => "archive", "revision" => digest, "sourceKey" => "manual"},
        "nativeManifestDigest" => package.manifest_digest,
        "collections" => collections,
        "parserVersion" => "native-v2",
        "contents" => [
          %{
            "contentKey" => "intro",
            "title" => title,
            "sourceDigest" => Datasets.digest(body),
            "normalizedContentDigest" => Datasets.digest(body),
            "bodyRef" => "intro.json",
            "links" => [],
            "assetKeys" => []
          }
        ]
      })

    Process.put(:package_files, files)
    assert {:ok, reviewed} = CMS.complete_doc_import(principal(), receipt(claim(job), data))
    select(ctx.site, ctx.actor, reviewed, targets, decisions)
  end

  defp transport do
    cache = :groupher_service_token_cache
    key = {"https://import.groupher.com/internal/import/dispatch", ["import:dispatch"]}
    old = :ets.lookup(cache, key)
    previous = Application.get_env(:groupher_server, Dispatch)
    :ets.insert(cache, {key, "fixture", System.system_time(:second) + 600})

    Application.put_env(:groupher_server, Dispatch,
      origin: "https://import.example",
      plug: {Req.Test, __MODULE__}
    )

    on_exit(fn ->
      :ets.delete(cache, key)
      :ets.insert(cache, old)

      if previous do
        Application.put_env(:groupher_server, Dispatch, previous)
      else
        Application.delete_env(:groupher_server, Dispatch)
      end
    end)

    Req.Test.stub(__MODULE__, fn conn ->
      assert conn.path_info == ~w(internal import package-file)
      {:ok, body, conn} = Plug.Conn.read_body(conn)

      Plug.Conn.send_resp(
        conn,
        200,
        Map.fetch!(Process.get(:package_files), Jason.decode!(body)["path"])
      )
    end)
  end

  defp bag(text) do
    %{
      "bodyHash" => Datasets.digest(text),
      "digest" => text,
      "html" => "<p>#{text}</p>",
      "json" => Jason.encode!([%{"children" => [%{"text" => text}], "type" => "p"}]),
      "markdown" => text,
      "plainText" => text,
      "schemaVersion" => CMS.Artiment.BodyBag.schema_version(),
      "thumbnail" => %{"version" => 1, "blocks" => [%{"type" => "paragraph", "text" => text}]},
      "toc" => []
    }
  end
end
