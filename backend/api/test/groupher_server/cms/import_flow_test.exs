defmodule GroupherServer.CMS.ImportFlowTest do
  use GroupherServer.TestMate, async: false

  alias Ecto.Adapters.SQL.Sandbox

  alias CMS.Artiment.BodyBag
  alias CMS.DocTree.Commands.{DeleteWorkspaceNode, Enqueue, ReleaseQueue}
  alias CMS.DocTree.Publish.Queue
  alias CMS.DocTree.Workflows.Import
  alias CMS.Import.{Datasets, Staging}
  alias CMS.Import.Model.{CollectionMapping, ContentMapping, Job, Plan}
  alias CMS.Import.Model.Job.{Attempt, Body, Item}

  alias CMS.Model.{
    ArticleCoAuthor,
    ArticleEvent,
    ArticleLifecycle,
    ArticlePublic,
    ArticleWorkingCopy,
    BindingInstance,
    DocsQueueArticle,
    DocsTreeNode,
    TrashAction
  }

  import GroupherServer.CMS.Import.FlowHelpers

  setup context do
    secret()
    if context[:committed_fixture], do: :ok, else: fixture()
  end

  defp fixture do
    {:ok, actor} = db_insert(:user)
    {:ok, community} = mock_community(actor)
    {:ok, site} = CMS.Docs.Collections.ensure_default(community)

    conn =
      simu_conn(:user, actor,
        passport: %{
          global: %{is_root: false, permissions: %{}},
          communities: %{
            site.slug => %{permissions: %{"doc.import" => true, "doc.queue.configure" => true}}
          },
          community_permissions: %{}
        }
      )

    {:ok, actor: actor, site: site, conn: conn}
  end

  test "清单和签名绑定原始字节，重放只保留一份数据", ctx do
    job = start(ctx.site, ctx.actor)
    key = claim(job)
    proof = receipt(key, dataset())

    assert {:error, :import_proof_invalid} =
             CMS.complete_doc_import(principal(), %{proof | manifest: proof.manifest <> " "})

    assert {:ok, %{status: :reviewing} = result} = CMS.complete_doc_import(principal(), proof)
    assert {:ok, ^result} = CMS.complete_doc_import(principal(), proof)
    changed = receipt(key, dataset(["other"]))
    assert {:error, :import_intent_conflict} = CMS.complete_doc_import(principal(), changed)
    assert [%{"sourceCollectionKey" => "manual"}] = result.source_collections
    stored = row(job)
    assert {:ok, {manifest, []}} = Datasets.read(stored)
    assert manifest == dataset()
    assert stored.dataset_digest == proof.dataset_digest
  end

  test "改选保留前版，确认绑定完整决定和当前版本，重复请求只派发一次", ctx do
    job = review(ctx.site, ctx.actor)
    first = select(ctx.site, ctx.actor, job, [target(ctx.site)])
    first_plan = frozen(first)
    choices = [%{target_key: "desktop", content_key: "intro", action: "independentCopy"}]
    next = select(ctx.site, ctx.actor, first, [target(ctx.site)], choices)
    refute frozen(next).plan_digest == first_plan.plan_digest
    assert length(Repo.all_by(Plan, job_id: row(job).id)) == 2

    assert {:error, :import_attempt_stale} =
             CMS.doc_import_plan(principal(), %{job_id: job.job_id, plan_revision: 1})

    input = confirmation(next, choices)

    for changed <- [%{input | plan_revision: 1}, %{input | decisions: []}] do
      assert {:error, :import_intent_conflict} =
               CMS.confirm_doc_import(ctx.site, job.job_id, ctx.actor, changed)
    end

    assert {:ok, %{status: :processing} = current} =
             CMS.confirm_doc_import(ctx.site, job.job_id, ctx.actor, input)

    assert {:ok, ^current} = CMS.confirm_doc_import(ctx.site, job.job_id, ctx.actor, input)
    assert [%Attempt{attempt: 1}] = Repo.all_by(Attempt, job_id: row(job).id, phase: "apply")
    assert [%Item{content_key: "intro"}] = Repo.all_by(Item, job_id: row(job).id)
  end

  test "GraphQL 回读冻结目标、来源集合、进度及计划", ctx do
    job = review(ctx.site, ctx.actor)
    selected = select(ctx.site, ctx.actor, job, [target(ctx.site)])

    query = """
    query ImportJob($community: String!, $jobId: ID!) {
      importJob(community: $community, jobId: $jobId) {
        jobId status planRevision expiresAt progress sourceCollections plan targets
        errorCode retryable actions
      }
    }
    """

    result = gq_query(ctx.conn, query, %{community: ctx.site.slug, jobId: job.job_id})
    assert result["jobId"] == job.job_id
    assert result["status"] == "reviewing"
    assert result["planRevision"] == 1
    assert result["plan"] == selected.plan
    assert result["sourceCollections"] == selected.source_collections
    assert result["progress"] == selected.progress
    assert [%{"existingCollectionId" => id}] = result["targets"]
    assert id == ctx.site.docs_collection_id
    assert {:ok, _, 0} = DateTime.from_iso8601(result["expiresAt"])
  end

  test "六篇分批暂存，重复结果幂等，原子写入草稿和映射并恢复提交回执", ctx do
    keys = Enum.map(1..6, &"page-#{&1}")
    bodies = Map.new(keys, &{&1, bag(&1)})
    {job, key} = processing(ctx, bodies)
    first = Enum.take(keys, 4)
    assert {:ok, %{staged: ^first, replayed: []}} = stage(key, bodies, first)
    assert {:ok, %{staged: [], replayed: ^first}} = stage(key, bodies, first)
    assert length(staged(job)) == 4
    assert {:error, :import_job_not_ready} = Import.apply(principal(), key)
    assert mappings(ctx) == []
    assert {:ok, %{pending_keys: pending}} = Staging.resume(principal(), key)
    assert pending == Enum.drop(keys, 4)
    assert {:ok, %{counts: %{"ready" => 6}}} = stage(key, bodies, pending)

    assert {:error, :import_intent_conflict} =
             Import.apply(principal(), %{key | plan_digest: Datasets.digest("other")})

    assert {:error, %{reason: :import_service_principal_invalid}} = Import.apply(ctx.actor, key)
    assert {:error, %{reason: :import_service_principal_invalid}} = Staging.resume(ctx.actor, key)
    assert {:ok, receipt} = Import.apply(principal(), key)
    assert {:ok, ^receipt} = Import.apply(principal(), key)
    assert map_size(receipt["articles"]) == 6
    assert row(job).status == :completed
    assert staged(job) == []
    assert {:error, :import_job_not_ready} = stage(key, bodies, first)

    rows = mappings(ctx)
    assert Enum.sort(Enum.map(rows, & &1.content_key)) == keys
    assert length(Enum.uniq_by(rows, & &1.article_id)) == 6
    assert {:ok, tree} = CMS.docs_workspace_tree(ctx.site, ctx.actor)
    assert length(Enum.filter(tree.nodes, &(&1.type == :page))) == 6

    for mapping <- rows do
      assert mapping.baseline["sourceDigest"] == Datasets.digest(mapping.content_key)

      assert mapping.baseline["normalizedContentDigest"] ==
               Datasets.digest(bodies[mapping.content_key]["json"])

      assert %BindingInstance{closed_at: nil} =
               Repo.get_by!(BindingInstance, article_id: mapping.article_id)

      assert {:ok, _} = CMS.doc_editor(ctx.site, mapping.article_id, ctx.actor)

      assert [
               %ArticleEvent{
                 type: :create,
                 source: :import,
                 service_ref: "service:import",
                 actor_id: actor
               }
             ] =
               Repo.all_by(ArticleEvent, article_id: mapping.article_id)

      assert actor == ctx.actor.id
    end
  end

  test "空正文和非空正文可以同批，嵌套目录保留层级与标题", ctx do
    bodies = %{"empty" => bag(""), "intro" => bag("A")}
    data = manifest(bodies)
    path = ["collections", Access.at(0), "tabs", Access.at(0), "groups", Access.at(0), "pages"]

    nested = %{
      "type" => "group",
      "nodeKey" => "nested",
      "title" => "Nested",
      "pages" => get_in(data, path)
    }

    {job, key} = processing(ctx, bodies, put_in(data, path, [nested]))
    assert {:ok, _} = stage(key, bodies, ~w(empty intro))
    assert {:ok, _} = Import.apply(principal(), key)
    assert row(job).status == :completed
    assert {:ok, tree} = CMS.docs_workspace_tree(ctx.site, ctx.actor)

    assert [outer, inner] =
             Enum.filter(tree.nodes, &(&1.type == :group)) |> Enum.sort_by(& &1.title)

    assert outer.title == "Guide"
    assert inner.parent_node_id == outer.node_id
    assert Enum.count(tree.nodes, &(&1.parent_node_id == inner.node_id)) == 2

    for mapping <- mappings(ctx) do
      work =
        Repo.get_by!(ArticleWorkingCopy, article_id: mapping.article_id, scope_type: :default)

      assert CMS.Articles.Body.document(work).plain_text ==
               bodies[mapping.content_key]["plainText"]
    end
  end

  test "共享创建只写一次，独立目标另行提交，失败重试不重放成功单元", ctx do
    {:ok, cloud} = CMS.Docs.Collections.create(ctx.site, %{slug: "cloud", title: "Cloud"})
    {:ok, sdk} = CMS.Docs.Collections.create(ctx.site, %{slug: "sdk", title: "SDK"})
    bodies = %{"intro" => bag("Shared")}
    reviewed = review(ctx.site, ctx.actor, manifest(bodies))
    targets = [target(ctx.site), target(cloud, "cloud"), target(sdk, "sdk")]

    choices =
      for name <- ~w(desktop cloud) do
        %{target_key: name, content_key: "intro", action: "share"}
      end

    selected = select(ctx.site, ctx.actor, reviewed, targets, choices)
    job = confirm(ctx, selected, choices)
    assert [shared, independent] = job.plan["units"]
    assert shared["targetKeys"] == ~w(cloud desktop)
    assert independent["targetKeys"] == ["sdk"]
    shared_key = claim_unit(job, shared)
    other_key = claim_unit(job, independent)
    assert {:ok, _} = stage(shared_key, bodies, ["intro"])
    assert {:ok, _} = stage(other_key, bodies, ["intro"])
    assert {:ok, receipt} = Import.apply(principal(), shared_key)
    assert map_size(receipt["articles"]) == 1
    assert map_size(receipt["collections"]) == 2
    assert [local] = mappings(ctx)

    assert [%{article_id: id}] =
             Repo.all_by(ContentMapping, collection_id: cloud.docs_collection_id)

    assert local.article_id == id
    assert Repo.all_by(ContentMapping, collection_id: sdk.docs_collection_id) == []
    assert length(staged(job)) == 1

    failure =
      other_key
      |> Map.drop([:dataset_digest, :plan_digest])
      |> Map.merge(%{error_code: "network", retryable: true})

    assert {:ok, %{status: :failed, retryable: true} = failed} =
             CMS.fail_doc_import(principal(), failure)

    command = Ecto.UUID.generate()

    assert {:ok, %{status: :processing} = retry} =
             CMS.retry_doc_import(
               ctx.site,
               job.job_id,
               ctx.actor,
               command,
               failed.retry_generation
             )

    assert {:ok, ^retry} =
             CMS.retry_doc_import(
               ctx.site,
               job.job_id,
               ctx.actor,
               command,
               failed.retry_generation
             )

    assert {:error, :import_attempt_stale} = Import.apply(principal(), other_key)
    assert {:ok, ^receipt} = Import.apply(principal(), shared_key)
    assert length(Repo.all_by(Attempt, job_id: row(job).id, phase: "apply")) == 3
    retry_key = claim_unit(job, independent, 2)
    assert {:ok, %{pending_keys: []}} = Staging.resume(principal(), retry_key)
    assert {:ok, second} = Import.apply(principal(), retry_key)
    refute Map.has_key?(second["articles"], id)
    assert row(job).status == :completed
    assert staged(job) == []
    assert length(Repo.all_by(ArticleEvent, article_id: id)) == 1
  end

  test "已选集合版本变化使整组回滚，另一目标新建集合和正文均不生效", ctx do
    spec = %{name: "Cloud", slug: "cloud", request_key: Ecto.UUID.generate()}
    fresh = %{target_key: "cloud", source_collection_keys: ["manual"], new_collection_spec: spec}
    bodies = %{"intro" => bag("Shared")}
    reviewed = review(ctx.site, ctx.actor, manifest(bodies))

    choices =
      for name <- ~w(desktop cloud) do
        %{target_key: name, content_key: "intro", action: "share"}
      end

    selected = select(ctx.site, ctx.actor, reviewed, [target(ctx.site), fresh], choices)
    job = confirm(ctx, selected, choices)
    key = claim_unit(job, hd(job.plan["units"]))
    assert {:ok, _} = stage(key, bodies, ["intro"])
    assert {:ok, queue} = Queue.read(ctx.site)

    assert {:ok, _} =
             CMS.create_docs_workspace_node(
               ctx.site,
               queue.tree_lock_version,
               %{type: :tab, title: "Manual change"},
               ctx.actor,
               Ecto.UUID.generate()
             )

    assert {:error, :import_intent_conflict} = Import.apply(principal(), key)
    assert length(staged(job)) == 1
    assert mappings(ctx) == []
    assert Repo.get_by(CMS.Model.DocsCollection, community_id: ctx.site.id, slug: "cloud") == nil

    assert Repo.all_by(DocsTreeNode, collection_id: ctx.site.docs_collection_id, type: :page) ==
             []

    assert row(job).result["unitReceipts"] in [nil, %{}]
  end

  test "暂存拒绝超限、异文和错误目标，转换失败与超限跳过保留已成功条目", ctx do
    bodies = %{"intro" => bag("Text"), "large" => bag("Large"), "failed" => bag("Failed")}
    {job, key} = processing(ctx, bodies)
    first = item("intro", bodies["intro"])
    assert {:error, :import_input_invalid} = batch(key, List.duplicate(first, 5))
    assert {:error, :import_input_invalid} = batch(key, [%{first | content_key: "other"}])

    assert {:error, :import_intent_conflict} =
             batch(key, [%{first | source_digest: Datasets.digest("different")}])

    oversized = put_in(first, [:body_bag, "html"], String.duplicate("x", 5 * 1024 * 1024))
    assert {:error, :import_input_invalid} = batch(key, [oversized])
    assert staged(job) == []

    failure = %{code: "converter_error", message: "failed", stage: "conversion"}
    failed = %{content_key: "failed", source_digest: Datasets.digest("failed"), failed: failure}

    skip = %{
      content_key: "large",
      source_digest: Datasets.digest("large"),
      skipped: %{code: "bad"}
    }

    assert {:error, :import_input_invalid} = batch(key, [skip])
    skip = %{skip | skipped: %{code: "content_too_large"}}

    assert {:ok, %{counts: %{"failed" => 1, "skipped" => 1, "ready" => 1}}} =
             batch(key, [first, skip, failed])

    assert [%Body{}] = staged(job)

    assert %Item{
             content_status: :failed,
             error_stage: "conversion",
             error_code: "converter_error"
           } =
             Repo.get_by!(Item, job_id: row(job).id, content_key: "failed")

    assert {:error, :import_job_not_ready} = Import.apply(principal(), key)
    assert mappings(ctx) == []
    assert {:error, :import_intent_conflict} = batch(key, [item("intro", bag("Changed"))])
    assert length(staged(job)) == 1
  end

  test "全部正文超限时不能提交空单元，失败回调不生成正文或映射", ctx do
    {job, key} = processing(ctx, %{"intro" => bag("Too large")})

    skip = %{
      content_key: "intro",
      source_digest: Datasets.digest("intro"),
      skipped: %{code: "content_too_large"}
    }

    assert {:ok, %{counts: %{"skipped" => 1}}} = batch(key, [skip])
    assert {:error, :import_job_not_ready} = Import.apply(principal(), key)
    failure = Map.drop(key, [:dataset_digest, :plan_digest])
    failure = Map.merge(failure, %{error_code: "content_too_large", retryable: false})
    assert {:ok, %{status: :failed, retryable: false}} = CMS.fail_doc_import(principal(), failure)
    assert staged(job) == []
    assert mappings(ctx) == []
  end

  test "重复导入沿用映射，等价内容无新历史，变更只更新原 D", ctx do
    first = commit(ctx, %{"intro" => bag("First")})
    [mapping] = mappings(ctx)
    id = mapping.article_id
    assert Map.has_key?(first["articles"], id)
    assert Repo.get_by(ArticleLifecycle, article_id: id)
    instance = Repo.get_by!(BindingInstance, article_id: id)
    same = commit(ctx, %{"intro" => bag("First")})
    assert same["articles"] == %{}
    assert length(Repo.all_by(ArticleEvent, article_id: id)) == 1
    next = commit(ctx, %{"intro" => bag("Second version")})
    assert Map.has_key?(next["articles"], id)
    assert [updated] = mappings(ctx)
    assert updated.article_id == id
    assert updated.revision > mapping.revision

    assert updated.baseline["normalizedContentDigest"] ==
             Datasets.digest(bag("Second version")["json"])

    assert Repo.get_by!(BindingInstance, article_id: id) == instance
    assert [%DocsTreeNode{}] = Repo.all_by(DocsTreeNode, doc_id: id, stage: :draft)
    assert {:ok, %{working_copy: draft}} = CMS.doc_editor(ctx.site, id, ctx.actor)
    assert CMS.Articles.Body.document(draft).plain_text == "Second version"

    assert [%ArticleEvent{type: :edit, source: :import, actor_id: actor} = edit] =
             Repo.all_by(ArticleEvent, article_id: id, type: :edit)

    assert actor == ctx.actor.id
    assert edit.working_copy_id == next["articles"][id]["workingCopyId"]
    assert edit.operation_ref != next["commandId"]
    assert edit.before_snapshot_id != edit.after_snapshot_id
  end

  test "导入新 D 不覆盖 Q 和 P，发布旧 Q 后新 D 保留", ctx do
    commit(ctx, %{"intro" => bag("Public")})
    [mapping] = mappings(ctx)
    id = mapping.article_id
    first = draft(id)
    queue = enqueue(ctx, first)

    assert {:ok, _} =
             ReleaseQueue.execute(ctx.site, queue.queue_revision, ctx.actor, Ecto.UUID.generate())

    refute Repo.get(ArticleWorkingCopy, first.id)
    public = Repo.get!(ArticlePublic, id)
    commit(ctx, %{"intro" => bag("Queued")})
    queued = draft(id)
    refute queued.id == first.id
    queue = enqueue(ctx, queued)
    member = Repo.get_by!(DocsQueueArticle, queue_id: queue.id, article_id: id)
    copy = Repo.get!(ArticleWorkingCopy, member.working_copy_id)
    commit(ctx, %{"intro" => bag("New draft")})
    assert Repo.get!(ArticlePublic, id) == public
    assert Repo.get!(ArticleWorkingCopy, copy.id) == copy
    assert Repo.get_by!(DocsQueueArticle, queue_id: queue.id, article_id: id) == member
    assert {:ok, unchanged} = Queue.read(ctx.site)
    assert unchanged.queue_revision == queue.queue_revision

    assert {:ok, _} =
             ReleaseQueue.execute(ctx.site, queue.queue_revision, ctx.actor, Ecto.UUID.generate())

    assert CMS.Articles.Body.document(draft(id)).plain_text == "New draft"
    assert Repo.get!(ArticlePublic, id).snapshot_id != public.snapshot_id
  end

  test "映射在确认后变化时拒绝覆盖，保留草稿和暂存内容", ctx do
    commit(ctx, %{"intro" => bag("Original")})
    [mapping] = mappings(ctx)
    before = draft(mapping.article_id)
    bodies = %{"intro" => bag("Replacement")}
    {job, key} = processing(ctx, bodies)
    assert {:ok, _} = stage(key, bodies, ["intro"])
    changed = Repo.update!(Ecto.Changeset.change(mapping, revision: mapping.revision + 1))
    assert {:error, :import_intent_conflict} = Import.apply(principal(), key)
    assert mappings(ctx) == [changed]
    assert draft(mapping.article_id) == before
    assert length(staged(job)) == 1
  end

  test "已删除的映射位置需要人工处置，拒绝静默恢复或覆盖回收记录", ctx do
    commit(ctx, %{"intro" => bag("Original")})
    [mapping] = mappings(ctx)
    page = Repo.get_by!(DocsTreeNode, doc_id: mapping.article_id, stage: :draft)
    assert {:ok, queue} = Queue.read(ctx.site)

    assert {:ok, _} =
             DeleteWorkspaceNode.execute(
               ctx.site,
               queue.tree_lock_version,
               queue.queue_revision,
               page.node_id,
               nil,
               ctx.actor,
               Ecto.UUID.generate()
             )

    trash = Repo.get_by!(TrashAction, community_id: ctx.site.id, root_ref: page.node_id)
    assert {:error, _} = CMS.doc_editor(ctx.site, mapping.article_id, ctx.actor)
    job = review(ctx.site, ctx.actor, manifest(%{"intro" => bag("Replacement")}))
    input = selection(job, [target(ctx.site)])

    assert {:error, :import_forbidden} =
             CMS.select_doc_import_targets(ctx.site, job.job_id, ctx.actor, input)

    assert row(job).plan_revision == 0

    assert Repo.get!(TrashAction, trash.id) == trash
    assert mappings(ctx) == [mapping]
    assert staged(job) == []
  end

  test "取消未完成任务幂等，迟到暂存和提交拒绝", ctx do
    bodies = %{"intro" => bag("Original")}
    {job, key} = processing(ctx, bodies)
    assert {:ok, _} = stage(key, bodies, ["intro"])
    assert length(staged(job)) == 1

    assert {:ok, %{status: :cancelled} = cancelled} =
             CMS.cancel_doc_import(ctx.site, job.job_id, ctx.actor)

    assert {:ok, ^cancelled} = CMS.cancel_doc_import(ctx.site, job.job_id, ctx.actor)
    assert {:error, :import_attempt_stale} = stage(key, bodies, ["intro"])
    assert {:error, :import_attempt_stale} = Import.apply(principal(), key)
    assert mappings(ctx) == []
    assert staged(job) == []
  end

  test "共享位置在确认后增加，旧计划拒绝覆盖，重新确认受众后才能写入", ctx do
    commit(ctx, %{"intro" => bag("Original")})
    [mapping] = mappings(ctx)
    before = draft(mapping.article_id)
    bodies = %{"intro" => bag("Updated")}
    {job, key} = processing(ctx, bodies)
    assert {:ok, _} = stage(key, bodies, ["intro"])
    assert {:ok, peer} = CMS.Docs.Collections.create(ctx.site, %{slug: "cloud", title: "Cloud"})
    add_import_peer_page(peer, mapping.article_id)
    assert {:error, :import_intent_conflict} = Import.apply(principal(), key)
    assert draft(mapping.article_id) == before
    assert mappings(ctx) == [mapping]
    assert length(staged(job)) == 1

    reviewed = review(ctx.site, ctx.actor, manifest(bodies))
    selected = select(ctx.site, ctx.actor, reviewed, [target(ctx.site)])
    assert Enum.any?(selected.plan["conflicts"], &(&1["code"] == "sharedAudience"))
    choices = [%{target_key: "desktop", content_key: "intro", action: "useSource"}]
    confirmed = select(ctx.site, ctx.actor, selected, [target(ctx.site)], choices)
    assert confirmed.plan["conflicts"] == []
    ready = confirm(ctx, confirmed, choices)
    next = claim_unit(ready, hd(ready.plan["units"]))
    assert {:ok, _} = stage(next, bodies, ["intro"])
    assert {:ok, receipt} = Import.apply(principal(), next)
    assert Map.has_key?(receipt["articles"], mapping.article_id)
    assert CMS.Articles.Body.document(draft(mapping.article_id)).plain_text == "Updated"
  end

  test "无正文权限和只读共同作者均不能借导入权限覆盖已有文章", ctx do
    commit(ctx, %{"intro" => bag("Original")})
    [mapping] = mappings(ctx)
    original = draft(mapping.article_id)

    for permissions <- [%{}, %{"article.read_draft" => true}] do
      {:ok, actor} = db_insert(:user)
      {:ok, author} = CMS.Articles.Persist.ensure_author_exists(actor)

      Repo.insert!(
        ArticleCoAuthor.changeset(%ArticleCoAuthor{}, %{
          article_id: mapping.article_id,
          author_id: author.id,
          joined_at: DateTime.utc_now(:second),
          permissions: permissions
        })
      )

      simu_conn(:user, actor,
        passport: %{
          global: %{is_root: false, permissions: %{}},
          communities: %{ctx.site.slug => %{permissions: %{"doc.import" => true}}},
          community_permissions: %{}
        }
      )

      reviewed = review(ctx.site, actor, manifest(%{"intro" => bag("New")}))
      input = selection(reviewed, [target(ctx.site)])

      assert {:error, :import_forbidden} =
               CMS.select_doc_import_targets(ctx.site, reviewed.job_id, actor, input)

      assert row(reviewed).plan_revision == 0
      assert mappings(ctx) == [mapping]
      assert draft(mapping.article_id) == original
    end
  end

  test "无映射同名目录禁止覆盖，失败时保留暂存及原草稿树", ctx do
    assert {:ok, queue} = Queue.read(ctx.site)

    assert {:ok, _} =
             CMS.create_docs_workspace_node(
               ctx.site,
               queue.tree_lock_version,
               %{type: :tab, title: "Docs"},
               ctx.actor,
               Ecto.UUID.generate()
             )

    original = Repo.all_by(DocsTreeNode, collection_id: ctx.site.docs_collection_id)
    bodies = %{"intro" => bag("New")}
    {job, key} = processing(ctx, bodies)
    assert {:ok, _} = stage(key, bodies, ["intro"])
    assert {:error, :duplicate_tree_identity} = Import.apply(principal(), key)
    assert Repo.all_by(DocsTreeNode, collection_id: ctx.site.docs_collection_id) == original
    assert mappings(ctx) == []
    assert length(staged(job)) == 1
  end

  test "导入引用只在发布时进入提及捕获，重放不重复登记", ctx do
    {target_community, article, _, _} = mock_article(:blog)
    host = CMS.ArtimentMentions.Config.site_host()
    url = "#{host}/#{target_community.slug}/blog/#{article_inner_id(article, target_community)}"

    json =
      Jason.encode!([
        %{
          "type" => "p",
          "children" => [
            %{"text" => "Imported reference "},
            %{"type" => "a", "url" => url, "children" => [%{"text" => "Blog"}]}
          ]
        }
      ])

    body = Map.put(bag("Imported reference Blog"), "json", json)
    commit(ctx, %{"mention" => body})
    [mapping] = mappings(ctx)
    id = mapping.article_id
    refute Repo.get_by(CMS.Model.Mentions.Relation, source_article_id: id)
    queue = enqueue(ctx, draft(id))
    command = Ecto.UUID.generate()
    assert {:ok, _} = ReleaseQueue.execute(ctx.site, queue.queue_revision, ctx.actor, command)
    assert [edge] = Repo.all_by(CMS.Model.Mentions.Relation, source_article_id: id)
    assert edge.target_article_id == article.id
    events = Repo.aggregate(CMS.Outbox.Event, :count)
    assert {:ok, _} = ReleaseQueue.execute(ctx.site, queue.queue_revision, ctx.actor, command)
    assert Repo.aggregate(CMS.Outbox.Event, :count) == events
    assert Repo.get!(CMS.Model.Mentions.Relation, edge.id) == edge
    assert Repo.aggregate(GroupherServer.Messaging.Model.Mention, :count) == 0
  end

  test "编辑器 GraphQL 回读已导入的标题目录", ctx do
    toc = [%{"id" => "import-heading", "level" => 2, "title" => "Import heading"}]
    body = Map.put(bag("Import heading body"), "toc", toc)
    commit(ctx, %{"headings" => body})
    [mapping] = mappings(ctx)

    query = """
    query ImportedDraftReadback($community: String!, $collectionId: ID!, $id: ID!) {
      docsEditor(community: $community, collectionId: $collectionId, articleId: $id) {
        workingCopy { revision bodyJson bodyMarkdown bodyMarkdownToc }
      }
    }
    """

    assert {:ok, %{data: %{"docsEditor" => %{"workingCopy" => draft}}} = response} =
             Absinthe.run(query, GroupherServerWeb.Schema,
               variables: %{
                 "community" => ctx.site.slug,
                 "collectionId" => ctx.site.docs_collection_id,
                 "id" => mapping.article_id
               },
               context: %{cur_user: ctx.actor}
             )

    refute Map.has_key?(response, :errors)
    assert draft["bodyMarkdownToc"]["items"] == toc
  end

  test "本地 Group 改名后重导原包，保留目录且可重放", ctx do
    bodies = %{"intro" => bag("Original")}
    commit(ctx, bodies)
    rename_navigation(ctx, :group, "Local group")
    {job, key} = processing(ctx, bodies)

    assert [%{"navigationDecision" => "keepLocal"}] =
             Enum.filter(job.plan["operations"], &(&1["nodeKey"] == "group"))

    assert {:ok, receipt} = Import.apply(principal(), key)
    assert {:ok, ^receipt} = Import.apply(principal(), key)
    assert navigation(ctx, :group).title == "Local group"
    {repeat, retry} = processing(ctx, bodies)
    assert repeat.plan["conflicts"] == []
    assert {:ok, _} = Import.apply(principal(), retry)
    assert navigation(ctx, :group).title == "Local group"

    rename_navigation(ctx, :group, "Edited again")
    reviewed = review(ctx.site, ctx.actor, manifest(bodies))
    selected = select(ctx.site, ctx.actor, reviewed, [target(ctx.site)])
    assert [%{"code" => "retainedChanged", "nodeKey" => "group"}] = selected.plan["conflicts"]
  end

  test "Tab 双方改名按稳定定位选择来源，正文仍独立更新", ctx do
    commit(ctx, %{"intro" => bag("Original")})
    rename_navigation(ctx, :tab, "Local tab")
    bodies = %{"intro" => bag("Updated")}

    data =
      put_in(
        manifest(bodies),
        ["collections", Access.at(0), "tabs", Access.at(0), "title"],
        "Source tab"
      )

    reviewed = review(ctx.site, ctx.actor, data)
    selected = select(ctx.site, ctx.actor, reviewed, [target(ctx.site)])

    assert [
             %{
               "code" => "divergentChanges",
               "targetKey" => "desktop",
               "sourceCollectionKey" => "manual",
               "nodeKey" => "tab",
               "contentKey" => nil
             }
           ] = selected.plan["conflicts"]

    decision = %{
      target_key: "desktop",
      source_collection_key: "manual",
      node_key: "tab",
      action: "useSource"
    }

    selected = select(ctx.site, ctx.actor, selected, [target(ctx.site)], [decision])
    assert selected.plan["conflicts"] == []
    job = confirm(ctx, selected, [decision])
    key = claim_unit(job, hd(job.plan["units"]))
    assert {:ok, _} = stage(key, bodies, ["intro"])
    assert {:ok, receipt} = Import.apply(principal(), key)
    assert {:ok, ^receipt} = Import.apply(principal(), key)
    assert navigation(ctx, :tab).title == "Source tab"
    [mapping] = mappings(ctx)
    assert CMS.Articles.Body.document(draft(mapping.article_id)).plain_text == "Updated"
  end

  test "Group 冲突选择保留本地，提交前再次改名拒绝旧计划", ctx do
    bodies = %{"intro" => bag("Original")}
    commit(ctx, bodies)
    rename_navigation(ctx, :group, "Local group")

    data =
      put_in(
        manifest(bodies),
        ["collections", Access.at(0), "tabs", Access.at(0), "groups", Access.at(0), "title"],
        "Source group"
      )

    reviewed = review(ctx.site, ctx.actor, data)
    selected = select(ctx.site, ctx.actor, reviewed, [target(ctx.site)])
    assert [%{"code" => "divergentChanges", "nodeKey" => "group"}] = selected.plan["conflicts"]

    decision = %{
      target_key: "desktop",
      source_collection_key: "manual",
      node_key: "group",
      action: "keepLocal"
    }

    selected = select(ctx.site, ctx.actor, selected, [target(ctx.site)], [decision])
    assert selected.plan["conflicts"] == []
    job = confirm(ctx, selected, [decision])
    key = claim_unit(job, hd(job.plan["units"]))
    rename_navigation(ctx, :group, "Newer group")
    assert {:error, :import_intent_conflict} = Import.apply(principal(), key)
    assert navigation(ctx, :group).title == "Newer group"
    assert row(job).status == :processing
    refute row(job).result["unitReceipts"]
  end

  for {content_action, nav_action, content_decision, nav_decision} <- [
        {nil, "useSource", "keepLocal", "update"},
        {"useSource", nil, "update", "keepLocal"},
        {"keepLocal", "useSource", "keepLocal", "update"},
        {"useSource", "keepLocal", "update", "keepLocal"}
      ] do
    test "页面正文 #{content_action || "自动"} 与导航 #{nav_action || "自动"} 分别提交并回读", ctx do
      check_page_actions(
        ctx,
        unquote(content_action),
        unquote(nav_action),
        unquote(content_decision),
        unquote(nav_decision)
      )
    end
  end

  defp check_page_actions(ctx, body_action, navigation_action, content_decision, nav_decision) do
    original = %{"intro" => bag("Original")}
    commit(ctx, original)
    [mapping] = mappings(ctx)
    work = draft(mapping.article_id)

    assert {:ok, _} =
             CMS.Articles.save_working_copy(
               Repo.get!(Article, mapping.article_id),
               ctx.site,
               work.id,
               %{body_bag: mock_body_bag(mock_rich_text("Local body"))},
               work.revision,
               ctx.actor,
               Ecto.UUID.generate()
             )

    local = draft(mapping.article_id)
    rename_navigation(ctx, :page, "Local page")
    bodies = if body_action, do: %{"intro" => bag("Source body")}, else: original
    data = manifest(bodies)

    data =
      if navigation_action do
        put_in(
          data,
          [
            "collections",
            Access.at(0),
            "tabs",
            Access.at(0),
            "groups",
            Access.at(0),
            "pages",
            Access.at(0),
            "title"
          ],
          "Source page"
        )
      else
        data
      end

    reviewed = review(ctx.site, ctx.actor, data)
    selected = select(ctx.site, ctx.actor, reviewed, [target(ctx.site)])

    choices =
      [
        body_action && %{target_key: "desktop", content_key: "intro", action: body_action},
        navigation_action &&
          %{
            target_key: "desktop",
            source_collection_key: "manual",
            node_key: "intro",
            action: navigation_action
          }
      ]
      |> Enum.reject(&is_nil/1)

    selected = select(ctx.site, ctx.actor, selected, [target(ctx.site)], choices)
    assert selected.plan["conflicts"] == []

    assert [%{"contentDecision" => ^content_decision, "navigationDecision" => ^nav_decision}] =
             Enum.filter(selected.plan["operations"], &(&1["nodeKey"] == "intro"))

    job = confirm(ctx, selected, choices)
    key = claim_unit(job, hd(job.plan["units"]))

    if content_decision == "update" do
      assert {:ok, _} = stage(key, bodies, ["intro"])
    end

    assert {:ok, receipt} = Import.apply(principal(), key)
    assert {:ok, ^receipt} = Import.apply(principal(), key)

    assert navigation(ctx, :page).title ==
             if(nav_decision == "update", do: "Source page", else: "Local page")

    persisted = draft(mapping.article_id)

    if content_decision == "keepLocal" do
      assert persisted == local
    else
      assert CMS.Articles.Body.document(persisted).plain_text == "Source body"
    end

    reviewed = review(ctx.site, ctx.actor, data)
    repeated = select(ctx.site, ctx.actor, reviewed, [target(ctx.site)])
    assert repeated.plan["conflicts"] == []
    [page] = Enum.filter(repeated.plan["operations"], &(&1["nodeKey"] == "intro"))

    assert page["contentDecision"] ==
             if(content_decision == "keepLocal", do: "keepLocal", else: "skip")

    assert page["navigationDecision"] ==
             if(nav_decision == "keepLocal", do: "keepLocal", else: "skip")
  end

  defp navigation(ctx, type) do
    Repo.get_by!(DocsTreeNode,
      collection_id: ctx.site.docs_collection_id,
      stage: :draft,
      type: type
    )
  end

  defp rename_navigation(ctx, type, title) do
    assert {:ok, queue} = Queue.read(ctx.site)

    assert {:ok, _} =
             CMS.DocTree.Commands.UpdateWorkspaceNode.execute(
               ctx.site,
               queue.tree_lock_version,
               navigation(ctx, type).node_id,
               %{title: title},
               ctx.actor,
               Ecto.UUID.generate()
             )
  end

  for change <- [:directory, :body] do
    test "确认后 #{change} 发生变化，超时可以收尾但旧计划不能重试", ctx do
      commit(ctx, %{"intro" => bag("Initial")})
      [mapping] = mappings(ctx)
      bodies = %{"intro" => bag("Replacement")}
      {job, key} = processing(ctx, bodies)
      assert {:ok, _} = stage(key, bodies, ["intro"])
      edit(ctx, mapping.article_id, unquote(change))
      local = draft(mapping.article_id)
      assert {:ok, queue} = Queue.read(ctx.site)
      [body] = staged(job)

      attempt = Repo.get_by!(Attempt, job_id: row(job).id, unit_id: key.unit_id)
      started = DateTime.add(DateTime.utc_now(:second), -1_300)
      Repo.update!(Ecto.Changeset.change(attempt, inserted_at: started))

      assert {:ok,
              %{status: :failed, error_code: "import_execution_timeout", retryable: true} = failed} =
               CMS.Import.Reconciliation.reconcile(ctx.site, job.job_id, ctx.actor)

      assert {:error, :import_attempt_stale} = Import.apply(principal(), key)

      assert {:error, :import_intent_conflict} =
               CMS.retry_doc_import(
                 ctx.site,
                 job.job_id,
                 ctx.actor,
                 Ecto.UUID.generate(),
                 failed.retry_generation
               )

      assert [%Attempt{attempt: 1, status: :failed}] =
               Repo.all_by(Attempt, job_id: row(job).id, unit_id: key.unit_id)

      assert row(job).status == :failed
      assert draft(mapping.article_id) == local
      assert {:ok, ^queue} = Queue.read(ctx.site)
      assert mappings(ctx) == [mapping]
      assert staged(job) == [body]
    end

    @tag :committed_fixture
    test "并发 #{change} 修改与提交串行化，拒绝过期计划" do
      Sandbox.unboxed_run(Repo, fn ->
        {:ok, actor} = db_insert(:user)
        community = committed_community(actor)
        {:ok, site} = CMS.Docs.Collections.ensure_default(community)
        ctx = %{site: site, actor: actor}

        try do
          simu_conn(:user, actor,
            passport: %{
              global: %{is_root: false, permissions: %{}},
              communities: %{
                site.slug => %{permissions: %{"doc.import" => true, "doc.queue.write" => true}}
              },
              community_permissions: %{}
            }
          )

          commit(ctx, %{"intro" => bag("Initial")})
          [mapping] = mappings(ctx)
          bodies = %{"intro" => bag("Replacement")}
          {job, key} = processing(ctx, bodies)
          assert {:ok, _} = stage(key, bodies, ["intro"])
          parent = self()

          assert {:ok, waiter} =
                   Repo.transaction(fn ->
                     edit(ctx, mapping.article_id, unquote(change))

                     waiter =
                       Task.async(fn ->
                         Sandbox.unboxed_run(Repo, fn ->
                           pid =
                             Repo.one!(
                               from(p in fragment("pg_backend_pid()"), select: fragment("?", p))
                             )

                           send(parent, {:apply_started, pid})
                           Import.apply(principal(), key)
                         end)
                       end)

                     assert_receive {:apply_started, pid}, 5_000
                     assert blocked?(pid)
                     waiter
                   end)

          assert {:error, :import_intent_conflict} = Task.await(waiter, 10_000)
          assert row(job).status == :processing
          assert length(staged(job)) == 1
          assert mappings(ctx) == [mapping]
          assert CMS.Articles.Body.document(draft(mapping.article_id)).plain_text == "Initial"
        after
          assert {:ok, :ok} = delete_committed_fixture(site)
        end
      end)
    end
  end

  @tag :committed_fixture
  test "暂存等待条目行锁跨过执行期限，旧尝试不能写入正文或推进进度" do
    Sandbox.unboxed_run(Repo, fn ->
      {:ok, actor} = db_insert(:user)
      community = committed_community(actor)
      {:ok, site} = CMS.Docs.Collections.ensure_default(community)
      ctx = %{site: site, actor: actor}

      try do
        simu_conn(:user, actor,
          passport: %{
            global: %{is_root: false, permissions: %{}},
            communities: %{
              site.slug => %{permissions: %{"doc.import" => true, "doc.queue.write" => true}}
            },
            community_permissions: %{}
          }
        )

        bodies = %{"intro" => bag("Pending")}
        {job, key} = processing(ctx, bodies)
        stored = row(job)
        [entry] = Repo.all_by(Item, job_id: stored.id)
        assert entry.content_status == :pending
        assert staged(job) == []
        attempt = Repo.get_by!(Attempt, job_id: stored.id, unit_id: key.unit_id)
        started = DateTime.add(DateTime.utc_now(:second), 3 - Attempt.seconds("apply"))
        attempt = Repo.update!(Ecto.Changeset.change(attempt, inserted_at: started))
        parent = self()

        assert {:ok, waiter} =
                 Repo.transaction(fn ->
                   Repo.one!(from(i in Item, where: i.id == ^entry.id, lock: "FOR UPDATE"))

                   waiter =
                     Task.async(fn ->
                       Sandbox.unboxed_run(Repo, fn ->
                         pid =
                           Repo.one!(
                             from(p in fragment("pg_backend_pid()"), select: fragment("?", p))
                           )

                         send(parent, {:staging_started, pid})
                         stage(key, bodies, ["intro"])
                       end)
                     end)

                   assert_receive {:staging_started, pid}, 5_000
                   assert blocked?(pid)
                   refute Attempt.due?(attempt)
                   deadline = Attempt.deadline(attempt, stored)

                   Process.sleep(
                     max(DateTime.diff(deadline, DateTime.utc_now(), :millisecond), 0) + 1
                   )

                   assert Attempt.due?(attempt)
                   assert blocked?(pid)
                   waiter
                 end)

        assert {:error, :import_attempt_stale} = Task.await(waiter, 10_000)
        assert Repo.get!(Item, entry.id) == entry
        assert staged(job) == []
        assert row(job).progress == stored.progress
        assert row(job).status == :processing
      after
        assert {:ok, :ok} = delete_committed_fixture(site)
      end
    end)
  end

  defp delete_committed_fixture(site) do
    Repo.transact_result(fn ->
      operations = Repo.all(from(j in Job, where: j.community_id == ^site.id, select: j.hash_id))

      sources =
        from(e in GroupherServer.EventHub.Model.Event,
          where:
            e.operation_ref in ^operations and
              e.type in ["doc_import_requested", "doc_import_preview_requested"]
        )

      ids = Repo.all(from(e in sources, select: e.id))

      # 已提交的导入提示不随社区级联删除；先按本夹具 Job 归属删除子项及来源。
      Repo.delete_all(
        from(w in GroupherServer.EventHub.Model.WorkItem, where: w.event_id in ^ids)
      )

      Repo.delete_all(sources)

      # 导航映射和保留决定由数据库级联删除，先解除集合及正文对连接的引用。
      for schema <- [CollectionMapping, ContentMapping] do
        Repo.delete_all(from(m in schema, where: m.community_id == ^site.id))
      end

      CMS.Seeds.FullCommunity.delete(site.slug)
    end)
  end

  defp edit(ctx, _, :directory) do
    assert {:ok, queue} = Queue.read(ctx.site)

    assert {:ok, _} =
             CMS.create_docs_workspace_node(
               ctx.site,
               queue.tree_lock_version,
               %{type: :tab, title: "New tab"},
               ctx.actor,
               Ecto.UUID.generate()
             )
  end

  defp edit(ctx, id, :body) do
    work = draft(id)

    assert {:ok, _} =
             CMS.Articles.save_working_copy(
               Repo.get!(Article, id),
               ctx.site,
               work.id,
               %{title: "Concurrent edit"},
               work.revision,
               ctx.actor,
               Ecto.UUID.generate()
             )
  end

  defp blocked?(pid) do
    Enum.reduce_while(1..200, false, fn _, _ ->
      blocked =
        Repo.exists?(
          from(p in fragment("pg_blocking_pids(?::integer)", ^pid),
            where: fragment("pg_backend_pid() = ANY(?)", p)
          )
        )

      case blocked do
        true ->
          {:halt, true}

        _ ->
          Process.sleep(10)
          {:cont, false}
      end
    end)
  end

  defp row(job), do: Repo.get_by!(Job, hash_id: job.job_id)
  defp staged(job), do: Repo.all_by(Body, job_id: row(job).id)
  defp mappings(ctx), do: Repo.all_by(ContentMapping, collection_id: ctx.site.docs_collection_id)
  defp draft(id), do: Repo.get_by!(ArticleWorkingCopy, article_id: id, scope_type: :default)

  defp manifest(bodies) do
    source = dataset(Enum.sort(Map.keys(bodies)))

    update_in(source["contents"], fn contents ->
      Enum.map(contents, fn content ->
        json = bodies[content["contentKey"]]["json"]
        Map.put(content, "normalizedContentDigest", Datasets.digest(json))
      end)
    end)
  end

  defp confirmation(job, decisions) do
    %{command_id: Ecto.UUID.generate(), plan_revision: job.plan_revision, decisions: decisions}
  end

  defp confirm(ctx, job, decisions) do
    input = confirmation(job, decisions)

    assert {:ok, %{status: :processing} = current} =
             CMS.confirm_doc_import(ctx.site, job.job_id, ctx.actor, input)

    current
  end

  defp processing(ctx, bodies, data \\ nil) do
    reviewed = review(ctx.site, ctx.actor, data || manifest(bodies))
    selected = select(ctx.site, ctx.actor, reviewed, [target(ctx.site)])
    assert selected.plan["conflicts"] == []
    job = confirm(ctx, selected, [])
    assert [unit] = job.plan["units"]
    {job, claim_unit(job, unit)}
  end

  defp claim_unit(job, unit, attempt \\ 1) do
    id = unit["unitId"]
    revision = job.plan_revision

    key = %{
      job_id: job.job_id,
      phase: "apply",
      plan_revision: revision,
      unit_id: id,
      attempt: attempt,
      instance_id: "import-#{job.job_id}-apply-#{attempt}-#{revision}-#{id}"
    }

    assert {:ok, %{claimed: true} = claim} = CMS.claim_doc_import(principal(), key)
    assert {:ok, ^claim} = CMS.claim_doc_import(principal(), key)
    Map.merge(key, Map.take(claim, [:dataset_digest, :plan_digest]))
  end

  defp commit(ctx, bodies) do
    {job, key} = processing(ctx, bodies)

    if job.progress["bodies"]["pending"] > 0 do
      assert {:ok, _} = stage(key, bodies, Map.keys(bodies))
    end

    assert {:ok, result} = Import.apply(principal(), key)
    assert {:ok, ^result} = Import.apply(principal(), key)
    assert row(job).status == :completed
    result
  end

  defp stage(key, bodies, keys) do
    batch(key, Enum.map(keys, &item(&1, bodies[&1])))
  end

  defp item(key, bag) do
    %{content_key: key, source_digest: Datasets.digest(key), body_bag: bag}
  end

  defp batch(key, items) do
    input = Map.merge(key, %{items: items, request_bytes: byte_size(Jason.encode!(items))})
    Staging.stage(principal(), input)
  end

  defp bag("") do
    empty = BodyBag.empty_doc()

    empty
    |> Map.drop([:plain_text, :body_hash, :schema_version])
    |> Map.merge(%{
      plainText: "",
      bodyHash: empty.body_hash,
      schemaVersion: BodyBag.schema_version()
    })
    |> Jason.encode!()
    |> Jason.decode!()
  end

  defp bag(text) do
    %{
      "bodyHash" => Datasets.digest(text),
      "digest" => text,
      "html" => "<p>#{text}</p>",
      "json" => Jason.encode!([%{"children" => [%{"text" => text}], "type" => "p"}]),
      "markdown" => text,
      "plainText" => text,
      "schemaVersion" => BodyBag.schema_version(),
      "thumbnail" => %{"version" => 1, "blocks" => [%{"type" => "paragraph", "text" => text}]},
      "toc" => []
    }
  end

  defp enqueue(ctx, work) do
    assert {:ok, queue} = Queue.read(ctx.site)
    entries = [%{article_id: work.article_id, default_revision: work.revision}]

    assert {:ok, _} =
             Enqueue.execute(
               ctx.site,
               queue.queue_revision,
               entries,
               ctx.actor,
               Ecto.UUID.generate()
             )

    assert {:ok, pending} = Queue.read(ctx.site)
    pending
  end

  defp add_import_peer_page(peer, article_id) do
    Enum.reduce([:tab, :group, :page], nil, fn type, parent ->
      attrs = %{
        community_id: peer.id,
        collection_id: peer.docs_collection_id,
        stage: :draft,
        type: type,
        node_id: Ecto.UUID.generate(),
        parent_node_id: parent,
        title: "Cloud",
        index: 0,
        doc_id: if(type == :page, do: article_id)
      }

      node = Repo.insert!(DocsTreeNode.changeset(%DocsTreeNode{}, attrs))
      node.node_id
    end)
  end
end
