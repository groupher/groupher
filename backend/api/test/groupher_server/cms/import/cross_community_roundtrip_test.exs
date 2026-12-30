defmodule GroupherServer.CMS.Import.CrossCommunityRoundtripTest do
  use GroupherServer.TestMate, async: false

  @moduletag sandbox_isolation: "REPEATABLE READ"
  import GroupherServer.CMS.Import.FlowHelpers

  alias CMS.Assets.DocImages
  alias CMS.DocTree.Commands.{BeginEdit, Enqueue, EnqueueNavigation, ReleaseQueue}
  alias CMS.DocTree.Publish.Queue
  alias CMS.DocTree.Workflows.Import
  alias CMS.Docs.Impact
  alias CMS.Import.{Datasets, Dispatch, DocAssets, Export, NativePackage, Staging}
  alias CMS.Import.DocAssets.Resource
  alias CMS.Import.Model.{ContentMapping, Job}
  alias CMS.Model.{Article, ArticleCoAuthor, ArticleEvent, ArticlePublic, ArticlePublicBody}
  alias CMS.Model.{ArticleWorkingCopy, CommunityAdmin, DocsTreeNode}

  @fixture Path.expand("../../../../../../docs/import/m3-0/a/B", __DIR__)
  @cache :groupher_service_token_cache
  @endpoint "ASSETS_HUB_DOCS_ENDPOINT"

  setup do
    # 只替代 Worker 文件传输、对象服务及服务令牌，不替代 CMS 授权和写入。
    secret()
    transport()
    :ok
  end

  test "图片和正文已暂存后超时，原领取身份不能重复上传或提交" do
    ctx = community()
    [key] = prepare(ctx, fixture())
    job = Repo.get_by!(Job, hash_id: key.job_id)
    attempt = Repo.get_by!(CMS.Import.Model.Job.Attempt, job_id: job.id, unit_id: key.unit_id)
    started = DateTime.add(DateTime.utc_now(:second), -1_300)
    Repo.update!(Ecto.Changeset.change(attempt, inserted_at: started))

    assert {:ok, %{status: :failed, error_code: "import_execution_timeout"}} =
             CMS.Import.Reconciliation.reconcile(ctx.site, job.hash_id, ctx.actor)

    {upload, batch} = Process.get(:staged_inputs)
    assert {:error, :import_attempt_stale} = DocAssets.authorize_upload(principal(), upload)
    assert {:error, :import_attempt_stale} = Staging.stage(principal(), batch)
    assert {:error, :import_attempt_stale} = Import.apply(principal(), key)
    assert article_ids(ctx) == []
    assert [%{status: :staged}] = Repo.all_by(Resource, community_id: ctx.site.id)
  end

  test "执行单元独立计时，已完成的回执只读，手动重试仅重派超时单元" do
    {ctx, job, done, pending, receipt, generation} = partially_failed_import()

    assert {:ok, %{status: :processing}} =
             CMS.retry_doc_import(
               ctx.site,
               job.hash_id,
               ctx.actor,
               Ecto.UUID.generate(),
               generation
             )

    attempts = Repo.all_by(CMS.Import.Model.Job.Attempt, job_id: job.id, phase: "apply")
    assert length(attempts) == 3
    assert [%{unit_id: id, status: :pending} = next] = Enum.filter(attempts, &(&1.attempt == 2))
    assert id == pending.unit_id
    assert {:error, :import_attempt_stale} = Import.apply(principal(), pending)
    retry = %{pending | attempt: 2, instance_id: next.instance_id}
    retry_identity = Map.drop(retry, [:dataset_digest, :plan_digest])
    assert {:ok, %{claimed: true}} = CMS.claim_doc_import(principal(), retry_identity)
    assert {:ok, %{pending_keys: []}} = Staging.resume(principal(), retry)
    assert {:ok, _} = Import.apply(principal(), retry)
    assert {:ok, ^receipt} = Import.apply(principal(), done)
    assert Repo.get!(Job, job.id).status == :completed
  end

  test "部分成功后失败目标的独立草稿变化，拒绝重试旧计划并保留成功回执" do
    {ctx, job, done, pending, receipt, generation} = partially_failed_import()
    assert {:ok, {plan, _digest}} = CMS.Import.Plans.frozen(job)
    [unit] = Enum.filter(plan["units"], &(&1["unitId"] == pending.unit_id))

    {site, content_key} =
      case unit["targetKeys"] do
        ["desktop"] -> {ctx.site, "desktop-intro"}
        ["cloud"] -> {ctx.cloud, "cloud-intro"}
      end

    mapping =
      Repo.get_by!(ContentMapping,
        collection_id: site.docs_collection_id,
        content_key: content_key
      )

    work = editable(site, mapping.article_id, ctx.actor)
    text = "local-edit-" <> Ecto.UUID.generate()

    assert {:ok, _} =
             CMS.Articles.save_working_copy(
               Repo.get!(Article, mapping.article_id),
               site,
               work.id,
               %{body_bag: mock_body_bag(mock_rich_text(text))},
               work.revision,
               ctx.actor,
               Ecto.UUID.generate()
             )

    before_retry = state(ctx)

    assert {:error, :import_intent_conflict} =
             CMS.retry_doc_import(
               ctx.site,
               job.hash_id,
               ctx.actor,
               Ecto.UUID.generate(),
               generation
             )

    assert {:ok, ^receipt} = Import.apply(principal(), done)
    assert {:error, :import_attempt_stale} = Import.apply(principal(), pending)
    assert state(ctx) == before_retry
    assert Repo.preload(Repo.get!(ArticleWorkingCopy, work.id), :body).body.json =~ text
    assert Repo.get!(Job, job.id).status == :failed
    attempts = Repo.all_by(CMS.Import.Model.Job.Attempt, job_id: job.id, phase: "apply")
    assert length(attempts) == 2
    assert Enum.all?(attempts, &(&1.attempt == 1))
  end

  test "B 跨社区草稿回环，保留共享、导航、互链和原图，重导零新增" do
    source = community()
    destination = community()
    assert source.site.id != destination.site.id
    assert Repo.all_by(DocsTreeNode, community_id: destination.site.id) == []

    files = fixture()
    assert {:ok, original} = NativePackage.validate(files)
    assert {:ok, first} = import_files(source, files)
    assert map_size(first["articles"]) == 3
    exported = export(source)
    assert {:ok, package} = NativePackage.validate(exported)
    assert map_size(package.bodies) == 3
    assert Enum.all?(Map.values(package.bodies), &(&1 != []))
    [original_image] = original.manifest["assets"]
    [exported_image] = package.manifest["assets"]

    assert Map.fetch!(exported, exported_image["path"]) ==
             Map.fetch!(files, original_image["path"])

    assert semantics(package) == semantics(normalized_source(original))
    refute String.contains?(exported["manifest.json"], source.site.docs_collection_id)

    assert {:ok, imported} = import_files(destination, exported)
    assert map_size(imported["articles"]) == 3
    assert map_size(imported["collections"]) == 2
    assert {:ok, received} = NativePackage.validate(export(destination))
    assert semantics(received) == semantics(package)
    assert state(source) != state(destination)
    before = state(destination)
    assert {:ok, replay} = import_files(destination, exported)
    assert replay["articles"] == %{}
    assert state(destination) == before

    # 撤销同一读取者的逐篇授权，交付前不得复用已经准备的凭据。
    {:ok, reader} = db_insert(:user)
    {:ok, author} = CMS.Articles.Persist.ensure_author_exists(reader)

    grants =
      for id <- article_ids(source) do
        Repo.insert!(
          ArticleCoAuthor.changeset(%ArticleCoAuthor{}, %{
            article_id: id,
            author_id: author.id,
            joined_at: DateTime.utc_now(:second),
            permissions: %{"article.read_draft" => true}
          })
        )
      end

    assert {:ok, %{token: token}} = Export.prepare(source.site, reader, selection_for(source))
    assert {:ok, _} = Export.package(source.site, reader, token)
    Repo.delete!(hd(grants))
    assert {:error, :export_forbidden} = Export.authorize_download(source.site, reader, token)
    assert {:error, :export_forbidden} = Export.package(source.site, reader, token)
  end

  test "公开包跨社区回环，私改只留在源草稿，重导零新增并重新发布", _ctx do
    source = community()
    destination = community()
    assert source.site.id != destination.site.id
    assert state(destination) == %{nodes: [], mappings: [], works: [], assets: []}

    files = visible_fixture()
    assert {:ok, original} = NativePackage.validate(files)
    assert {:ok, first} = import_files(source, files)
    assert map_size(first["articles"]) == 3
    publish_all(source)
    assert {:ok, before} = NativePackage.validate(export(source, "public"))
    assert semantics(before) == semantics(normalized_source(original))

    assert length(
             Repo.all_by(DocsTreeNode, community_id: source.site.id, stage: :public, type: :link)
           ) == 1

    private = "private-draft-" <> Ecto.UUID.generate()

    intro =
      Repo.get_by!(ContentMapping,
        collection_id: source.site.docs_collection_id,
        content_key: "desktop-intro"
      )

    head = Repo.get!(ArticlePublic, intro.article_id)
    body = Repo.get!(ArticlePublicBody, intro.article_id)
    work = editable(source.site, intro.article_id, source.actor)

    assert {:ok, _} =
             CMS.Articles.save_working_copy(
               Repo.get!(Article, intro.article_id),
               source.site,
               work.id,
               %{body_bag: mock_body_bag(mock_rich_text(private))},
               work.revision,
               source.actor,
               Ecto.UUID.generate()
             )

    assert Repo.preload(Repo.get!(ArticleWorkingCopy, work.id), :body).body.json =~ private
    assert Repo.get!(ArticlePublic, intro.article_id) == head
    assert Repo.get!(ArticlePublicBody, intro.article_id) == body

    exported = export(source, "public")
    refute Enum.any?(Map.values(exported), &String.contains?(&1, private))
    assert {:ok, package} = NativePackage.validate(exported)
    assert package.manifest["scope"] == "public"
    assert semantics(package) == semantics(before)
    assert {:ok, imported} = import_files(destination, exported)
    assert map_size(imported["articles"]) == 3
    assert map_size(imported["collections"]) == 2
    assert MapSet.disjoint?(MapSet.new(article_ids(source)), MapSet.new(article_ids(destination)))
    assert_drafts_only(destination)
    initial = state(destination)
    events = for id <- article_ids(destination), do: Repo.all_by(ArticleEvent, article_id: id)
    assert {:ok, replay} = import_files(destination, exported)
    assert replay["articles"] == %{}
    assert state(destination) == initial

    assert events ==
             for(id <- article_ids(destination), do: Repo.all_by(ArticleEvent, article_id: id))

    assert_drafts_only(destination)

    publish_all(destination)
    assert {:ok, received} = NativePackage.validate(export(destination, "public"))
    assert received.manifest["scope"] == "public"
    assert semantics(received) == semantics(package)
    assert received.assets == package.assets

    assert length(
             Repo.all_by(DocsTreeNode,
               community_id: destination.site.id,
               stage: :public,
               type: :link
             )
           ) == 1
  end

  test "完整暂存后撤销导入权限，不能创建任何正文、节点或绑定" do
    ctx = community()
    {:ok, actor} = db_insert(:user)
    grant(ctx.site, actor)
    ctx = %{ctx | actor: actor}
    admin = Repo.get_by!(CommunityAdmin, community_id: ctx.site.id, user_id: actor.id)
    refute admin.is_lord
    assert {:ok, %{is_root: false}} = GroupherServer.Passport.Store.global_facts(actor.id)
    assert {:ok, _} = CMS.Gate.access_check(actor, :import_docs, ctx.site)
    assert [key] = prepare(ctx, fixture())
    before = state(ctx)

    permissions = Map.delete(admin.permissions, "doc.import")
    Repo.update!(CommunityAdmin.changeset(admin, %{permissions: permissions}))
    persisted = Repo.get!(CommunityAdmin, admin.id)
    refute Map.has_key?(persisted.permissions, "doc.import")
    refute persisted.is_lord
    assert {:error, _} = CMS.Gate.access_check(actor, :import_docs, ctx.site)
    assert {:error, :import_forbidden} = Import.apply(principal(), key)
    job = Repo.get_by!(Job, hash_id: key.job_id)
    attempt = Repo.get_by!(CMS.Import.Model.Job.Attempt, job_id: job.id, unit_id: key.unit_id)
    started = DateTime.add(DateTime.utc_now(:second), -1_300)
    Repo.update!(Ecto.Changeset.change(attempt, inserted_at: started))

    assert {:error, :import_forbidden} =
             CMS.Import.Reconciliation.reconcile(ctx.site, job.hash_id, actor)

    assert Repo.get!(CMS.Import.Model.Job.Attempt, attempt.id).status == :claimed
    assert state(ctx) == before
    assert article_ids(ctx) == []
    assert [%{status: :staged}] = Repo.all_by(Resource, community_id: ctx.site.id)
  end

  defp partially_failed_import do
    previous = Application.get_env(:groupher_server, :docs_import_execution)

    Application.put_env(:groupher_server, :docs_import_execution,
      analyze_seconds: 60,
      apply_seconds: 90
    )

    on_exit(fn ->
      if previous do
        Application.put_env(:groupher_server, :docs_import_execution, previous)
      else
        Application.delete_env(:groupher_server, :docs_import_execution)
      end
    end)

    ctx = community()
    files = fixture()
    assert {:ok, _} = import_files(ctx, files)
    [done, pending] = prepare(ctx, files)
    job = Repo.get_by!(Job, hash_id: done.job_id)
    attempt = Repo.get_by!(CMS.Import.Model.Job.Attempt, job_id: job.id, unit_id: pending.unit_id)
    started = DateTime.add(DateTime.utc_now(:second), -75)
    Repo.update!(Ecto.Changeset.change(attempt, inserted_at: started))
    Process.put(:running_units, [done, pending])

    assert {:ok, %{status: :processing}} =
             CMS.Import.Reconciliation.reconcile(ctx.site, job.hash_id, ctx.actor)

    identity = Map.drop(pending, [:dataset_digest, :plan_digest])
    assert {:ok, _} = CMS.claim_doc_import(principal(), identity)
    assert Repo.get!(CMS.Import.Model.Job.Attempt, attempt.id).inserted_at == started
    started = DateTime.add(DateTime.utc_now(:second), -91)
    Repo.update!(Ecto.Changeset.change(attempt, inserted_at: started))
    assert {:error, :import_attempt_stale} = Import.apply(principal(), pending)

    Process.put(:running_units, [done])

    assert {:ok, %{status: :processing}} =
             CMS.Import.Reconciliation.reconcile(ctx.site, job.hash_id, ctx.actor)

    assert Repo.get!(CMS.Import.Model.Job.Attempt, attempt.id).status == :failed
    assert {:error, :import_attempt_stale} = CMS.claim_doc_import(principal(), identity)
    assert {:error, :import_attempt_stale} = Staging.resume(principal(), pending)
    failure = Map.merge(identity, %{error_code: "import_workflow_failed", retryable: true})
    assert {:error, :import_attempt_stale} = CMS.fail_doc_import(principal(), failure)
    assert {:ok, receipt} = Import.apply(principal(), done)

    assert {:ok,
            %{status: :failed, error_code: "import_execution_timeout", retryable: true} = failed} =
             CMS.Import.Reconciliation.reconcile(ctx.site, job.hash_id, ctx.actor)

    assert {:ok, ^receipt} = Import.apply(principal(), done)

    {ctx, job, done, pending, receipt, failed.retry_generation}
  end

  defp community do
    {:ok, actor} = db_insert(:user)
    {:ok, community} = mock_community(actor)
    {:ok, site} = CMS.Docs.Collections.ensure_default(community)
    {:ok, cloud} = CMS.Docs.Collections.create(site, %{slug: "cloud", title: "Cloud"})
    grant(site, actor)
    %{actor: actor, site: site, cloud: cloud}
  end

  defp grant(site, actor) do
    simu_conn(:user, actor,
      passport: %{
        global: %{is_root: false, permissions: %{}},
        communities: %{
          site.slug => %{permissions: %{"doc.import" => true, "doc.queue.configure" => true}}
        },
        community_permissions: %{}
      }
    )
  end

  defp fixture do
    bytes = File.read!(Path.join(@fixture, "manifest.json"))
    manifest = Jason.decode!(bytes)

    Map.new(manifest["contents"] ++ manifest["assets"], fn item ->
      path = item["path"]
      {path, File.read!(Path.join(@fixture, path))}
    end)
    |> Map.put("manifest.json", bytes)
  end

  defp visible_fixture do
    files = fixture()
    manifest = Jason.decode!(files["manifest.json"])

    path = [
      "collections",
      Access.at(0),
      "tabs",
      Access.at(0),
      "groups",
      Access.at(0),
      "pages",
      Access.at(1),
      "pages",
      Access.at(0),
      "hidden"
    ]

    assert get_in(manifest, path) == true
    Map.put(files, "manifest.json", Jason.encode!(put_in(manifest, path, false)))
  end

  defp assert_drafts_only(ctx) do
    assert Repo.all_by(DocsTreeNode, community_id: ctx.site.id, stage: :public) == []

    assert length(
             Repo.all_by(DocsTreeNode, community_id: ctx.site.id, stage: :draft, type: :page)
           ) == 4

    assert length(article_ids(ctx)) == 3

    for id <- article_ids(ctx) do
      assert Repo.get(ArticlePublic, id) == nil
      assert Repo.get(ArticlePublicBody, id) == nil
      assert [%{scope_type: :default}] = Repo.all_by(ArticleWorkingCopy, article_id: id)
    end
  end

  defp publish_all(ctx) do
    for site <- [ctx.site, ctx.cloud] do
      nodes = Repo.all_by(DocsTreeNode, collection_id: site.docs_collection_id, stage: :draft)

      entries =
        for %{type: :page, doc_id: id} <- nodes do
          work = editable(site, id, ctx.actor)
          %{article_id: id, default_revision: work.revision}
        end

      assert {:ok, queue} = Queue.read(site)

      assert {:ok, _} =
               Enqueue.execute(
                 site,
                 queue.queue_revision,
                 entries,
                 ctx.actor,
                 Ecto.UUID.generate()
               )

      release(site, ctx.actor)
      ids = for node <- nodes, node.type in [:link, :pin], do: node.node_id
      assert {:ok, queue} = Queue.read(site)

      assert {:ok, _} =
               EnqueueNavigation.execute(
                 site,
                 queue.tree_lock_version,
                 queue.queue_revision,
                 ids,
                 ctx.actor,
                 Ecto.UUID.generate()
               )

      release(site, ctx.actor)
    end
  end

  defp editable(site, id, actor) do
    case Repo.get_by(ArticleWorkingCopy, article_id: id, scope_type: :default) do
      nil ->
        public = Repo.get!(ArticlePublic, id)

        assert {:ok, opened} =
                 BeginEdit.execute(site, id, public.snapshot_id, actor, Ecto.UUID.generate())

        Repo.get!(ArticleWorkingCopy, opened.working_copy_id)

      work ->
        work
    end
  end

  defp release(site, actor) do
    assert {:ok, queue} = Queue.read(site)
    assert {:ok, %{token: token}} = Impact.preview(site, actor)

    assert {:ok, _} =
             ReleaseQueue.execute(site, queue.queue_revision, actor, Ecto.UUID.generate(), token)
  end

  defp selection_for(ctx) do
    %{
      collection_ids: [ctx.site.docs_collection_id, ctx.cloud.docs_collection_id],
      scope: "draft",
      format: "native",
      exclude_external: false
    }
  end

  defp export(ctx, scope \\ "draft") do
    assert {:ok, %{token: token, blockers: [], page_count: 4, content_count: 3, asset_count: 1}} =
             Export.prepare(ctx.site, ctx.actor, %{selection_for(ctx) | scope: scope})

    assert {:ok, %{files: files}} = Export.package(ctx.site, ctx.actor, token)
    assert {:ok, :pass} = Export.authorize_download(ctx.site, ctx.actor, token)
    files
  end

  defp article_ids(ctx) do
    Repo.all_by(ContentMapping, community_id: ctx.site.id)
    |> Enum.map(& &1.article_id)
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp state(ctx) do
    ids = article_ids(ctx)

    %{
      nodes: Repo.all_by(DocsTreeNode, community_id: ctx.site.id) |> Enum.sort_by(& &1.id),
      mappings: Repo.all_by(ContentMapping, community_id: ctx.site.id) |> Enum.sort_by(& &1.id),
      works:
        Enum.map(ids, &Repo.get_by!(ArticleWorkingCopy, article_id: &1, scope_type: :default)),
      assets: Repo.all_by(Resource, community_id: ctx.site.id) |> Enum.sort_by(& &1.id)
    }
  end

  defp import_files(ctx, files) do
    keys = prepare(ctx, files)

    results =
      for key <- keys do
        assert {:ok, result} = Import.apply(principal(), key)
        assert {:ok, ^result} = Import.apply(principal(), key)
        result
      end

    assert Repo.get_by!(Job, hash_id: hd(keys).job_id).status == :completed

    merged =
      for name <- ["articles", "collections"], into: %{} do
        entries = Enum.flat_map(results, &Map.to_list(&1[name]))
        assert length(entries) == map_size(Map.new(entries))
        {name, Map.new(entries)}
      end

    {:ok, merged}
  end

  defp prepare(ctx, files) do
    assert {:ok, package} = NativePackage.validate(files)
    revision = archive(ctx, package.manifest["sourceKey"], files)
    data = dataset_for(package, revision)
    Process.put(:package_files, files)
    input = revision.job |> claim() |> receipt(data)
    assert {:ok, %{status: :reviewing} = reviewed} = CMS.complete_doc_import(principal(), input)

    targets =
      for collection <- package.manifest["collections"] do
        name = if collection["slug"] == "cloud", do: "cloud", else: "desktop"
        site = if name == "cloud", do: ctx.cloud, else: ctx.site
        %{target(site, name) | source_collection_keys: [collection["sourceCollectionKey"]]}
      end

    [shared] =
      for {key, count} <- Enum.frequencies(Map.values(package.pages)), count == 2, do: key

    decisions =
      for name <- ~w(desktop cloud), do: %{target_key: name, content_key: shared, action: "share"}

    selected = select(ctx.site, ctx.actor, reviewed, targets, decisions)
    assert selected.plan["conflicts"] == []

    command = %{
      command_id: Ecto.UUID.generate(),
      plan_revision: selected.plan_revision,
      decisions: decisions
    }

    assert {:ok, job} = CMS.confirm_doc_import(ctx.site, selected.job_id, ctx.actor, command)
    units = job.plan["units"]
    targets = Enum.flat_map(units, & &1["targetKeys"])
    assert Enum.sort(targets) == ~w(cloud desktop)

    writes = Enum.filter(job.plan["operations"], &(&1["contentDecision"] in ~w(create update)))

    if writes == [] do
      # 已有正式位置可直接引用，且没有共享正文写入，两个集合分别提交。
      assert Enum.map(units, & &1["targetKeys"]) |> Enum.sort() == [["cloud"], ["desktop"]]
      assert Enum.all?(units, &(&1["dependencies"] == []))
      assert Enum.all?(job.plan["operations"], &is_binary(&1["treeNodeId"]))
    else
      assert [_] = units
    end

    for unit <- units do
      prepare_unit(job, unit, data, package, files, shared)
    end
  end

  defp prepare_unit(job, unit, data, package, files, shared) do
    id = unit["unitId"]

    key = %{
      job_id: job.job_id,
      phase: "apply",
      plan_revision: job.plan_revision,
      unit_id: id,
      attempt: 1,
      instance_id: "import-#{job.job_id}-apply-1-#{job.plan_revision}-#{id}"
    }

    assert {:ok, claim} = CMS.claim_doc_import(principal(), key)
    key = Map.merge(key, Map.take(claim, [:dataset_digest, :plan_digest]))
    assert {:ok, %{pending_keys: pending}} = Staging.resume(principal(), key)

    if pending != [] do
      assert shared in pending

      [row] =
        Enum.filter(job.plan["operations"], fn op ->
          op["contentKey"] == shared and op["contentDecision"] in ["create", "update"]
        end)

      [asset] = package.manifest["assets"]

      upload =
        Map.merge(key, %{
          target_key: row["targetKey"],
          content_key: shared,
          asset_key: asset["assetKey"]
        })

      assert {:ok, _} = DocAssets.stage(principal(), upload, files[asset["path"]])

      assert {:ok, refreshed} =
               CMS.claim_doc_import(principal(), Map.drop(key, [:dataset_digest, :plan_digest]))

      items =
        for content <- data["contents"], content["contentKey"] in pending do
          name = content["contentKey"]
          body = rewrite(package.bodies[name], refreshed.references[name])
          bag = mock_body_bag(Jason.encode!(body)) |> Jason.encode!() |> Jason.decode!()
          %{content_key: name, source_digest: content["sourceDigest"], body_bag: bag}
        end

      batch = Map.merge(key, %{items: items, request_bytes: byte_size(Jason.encode!(items))})
      assert {:ok, _} = Staging.stage(principal(), batch)
      Process.put(:staged_inputs, {upload, batch})
    end

    key
  end

  defp archive(ctx, source, files) do
    entries = Enum.map(files, fn {path, bytes} -> {String.to_charlist(path), bytes} end)
    assert {:ok, {_, zip}} = :zip.create(~c"docs.zip", entries, [:memory])
    digest = Datasets.digest(zip)
    ref = "import/uploads/#{Ecto.UUID.generate()}.zip"
    expiry = DateTime.utc_now(:second) |> DateTime.add(1800) |> DateTime.to_iso8601()
    fields = ["archive", ctx.site.id, ctx.actor.id, source, ref, digest, expiry]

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
      source_key: source,
      artifact_ref: ref,
      digest: digest,
      expires_at: expiry,
      proof: proof
    }

    assert {:ok, _} = CMS.register_doc_import_archive(principal(), upload)

    input = %{
      command_id: Ecto.UUID.generate(),
      source: %{platform: "archive", source_key: source, artifact_ref: ref}
    }

    assert {:ok, job} = CMS.start_doc_import(ctx.site, ctx.actor, input)
    %{job: job, digest: digest}
  end

  defp dataset_for(package, revision) do
    manifest = package.manifest

    titles =
      for collection <- manifest["collections"],
          tab <- collection["tabs"],
          group <- tab["groups"],
          page <- pages(group["pages"]),
          into: %{} do
        {page["contentKey"], page["title"]}
      end

    contents =
      for item <- manifest["contents"] do
        key = item["contentKey"]
        nodes = package.bodies[key]

        links =
          for %{"type" => "a", "target" => target} <- flatten(nodes) do
            case target do
              %{"sourceCollectionKey" => source, "nodeKey" => node} ->
                Map.put(target, "contentKey", package.pages[{source, node}])

              _ ->
                target
            end
          end

        assets = for %{"type" => "img", "assetKey" => asset} <- nodes, do: asset

        %{
          "contentKey" => key,
          "title" => titles[key],
          "sourceDigest" => item["digest"],
          "normalizedContentDigest" => Datasets.digest(Jason.encode!(nodes)),
          "bodyRef" => item["path"],
          "links" => links,
          "assetKeys" => Enum.uniq(assets)
        }
      end

    %{
      "schemaVersion" => 2,
      "source" => %{
        "platform" => "archive",
        "sourceKey" => manifest["sourceKey"],
        "revision" => revision.digest
      },
      "nativeManifestDigest" => package.manifest_digest,
      "codecVersion" => "plate-v1",
      "parserVersion" => "native-v2",
      "contents" => contents,
      "collections" => manifest["collections"],
      "assets" => manifest["assets"],
      "diagnostics" => []
    }
  end

  defp pages(nodes) do
    Enum.flat_map(nodes, fn
      %{"type" => "group", "pages" => children} -> pages(children)
      %{"type" => "page"} = page -> [page]
      _ -> []
    end)
  end

  defp flatten(nodes), do: Enum.flat_map(nodes, &[&1 | flatten(Map.get(&1, "children", []))])

  # 只模拟 Worker 的引用替换及 BodyBag 生成，所有目标地址取自真实领取结果。
  defp rewrite(nodes, refs) do
    Enum.map(nodes, fn
      %{"type" => "img", "assetKey" => key} = node ->
        node
        |> Map.delete("assetKey")
        |> Map.put("assetPublicRef", Map.fetch!(refs["assets"], key))

      %{"type" => "a", "target" => target} = node ->
        link = Enum.find(refs["links"], &(Map.take(&1, Map.keys(target)) == target))
        href = if node["anchor"], do: link["href"] <> "#" <> node["anchor"], else: link["href"]
        node |> Map.drop(["target", "anchor"]) |> Map.put("url", href)

      %{"children" => children} = node ->
        %{node | "children" => rewrite(children, refs)}

      node ->
        node
    end)
  end

  # 只规范化来源。组在前，组与叶子各自保持原顺序，实际导出顺序直接比较。
  defp normalized_source(package) do
    update_in(package.manifest["collections"], fn collections ->
      Enum.map(collections, fn collection ->
        update_in(collection["tabs"], fn tabs ->
          Enum.map(tabs, fn tab ->
            %{tab | "groups" => Enum.map(tab["groups"], &normalize_group/1)}
          end)
        end)
      end)
    end)
  end

  defp normalize_group(group) do
    {groups, leaves} = Enum.split_with(group["pages"], &(&1["type"] == "group"))
    %{group | "pages" => Enum.map(groups, &normalize_group/1) ++ leaves}
  end

  # 跨社区的键会重新分配。用集合内正式位置及共享位置集合比较完整语义。
  defp semantics(package) do
    collections = package.manifest["collections"]

    positions =
      for collection <- collections,
          tab <- collection["tabs"],
          group <- tab["groups"],
          page <- pages(group["pages"]),
          into: %{} do
        {{collection["sourceCollectionKey"], page["nodeKey"]}, {side(collection), page["title"]}}
      end

    identities =
      package.pages
      |> Enum.group_by(&elem(&1, 1), fn {position, _} -> Map.fetch!(positions, position) end)
      |> Map.new(fn {key, locations} -> {key, Enum.sort(locations)} end)

    bodies =
      Map.new(package.bodies, fn {key, nodes} ->
        normalized =
          Enum.map(nodes, fn
            %{"type" => "img", "assetKey" => ref} = node ->
              %{node | "assetKey" => Map.fetch!(package.assets, ref)}

            %{"children" => children} = node ->
              children =
                Enum.map(children, fn
                  %{"type" => "a", "target" => target} = link ->
                    %{link | "target" => address(target, package, positions, identities)}

                  child ->
                    child
                end)

              %{node | "children" => children}
          end)

        {identities[key], normalized}
      end)

    navigation =
      Map.new(collections, fn collection ->
        source = collection["sourceCollectionKey"]
        pins = Enum.map(collection["pins"], &Map.fetch!(positions, {source, &1["nodeKey"]}))

        tabs =
          Enum.map(collection["tabs"], fn tab ->
            groups = Enum.map(tab["groups"], &group(&1, package, positions, identities))
            {tab["title"], groups}
          end)

        {side(collection), {tabs, pins}}
      end)

    {navigation, bodies}
  end

  defp side(%{"slug" => "cloud"}), do: :cloud
  defp side(_), do: :desktop

  defp group(group, package, positions, identities) do
    children =
      Enum.map(group["pages"], fn
        %{"type" => "group"} = nested ->
          group(nested, package, positions, identities)

        %{"type" => "page"} = page ->
          {:page, page["title"], identities[page["contentKey"]], page["hidden"] == true,
           page["unlisted"] == true}

        %{"type" => "link"} = link ->
          {:link, link["title"], address(link["target"], package, positions, identities),
           link["anchor"]}
      end)

    {group["title"], children}
  end

  defp address(%{"sourceCollectionKey" => collection, "nodeKey" => node}, _, positions, _) do
    Map.fetch!(positions, {collection, node})
  end

  defp address(%{"contentKey" => key}, _, _, identities) do
    Enum.find(identities[key], &(elem(&1, 0) == :desktop))
  end

  defp transport do
    endpoint = System.get_env(@endpoint)

    previous =
      for module <- [Dispatch, DocImages],
          do: {module, Application.get_env(:groupher_server, module)}

    tokens =
      for key <- [
            {"https://import.groupher.com/internal/import/dispatch", ["import:dispatch"]},
            {"https://assets.groupher.com/internal", ["assets:docs:put"]},
            {"https://assets.groupher.com/internal", ["assets:docs:get"]}
          ] do
        old = :ets.lookup(@cache, key)
        :ets.insert(@cache, {key, "fixture", System.system_time(:second) + 600})
        {key, old}
      end

    System.put_env(@endpoint, "https://assets.example")

    Application.put_env(:groupher_server, Dispatch,
      origin: "https://import.example",
      plug: {Req.Test, __MODULE__}
    )

    Application.put_env(:groupher_server, DocImages, plug: {Req.Test, __MODULE__})

    on_exit(fn ->
      for {key, old} <- tokens do
        :ets.delete(@cache, key)
        :ets.insert(@cache, old)
      end

      for {module, value} <- previous do
        if value do
          Application.put_env(:groupher_server, module, value)
        else
          Application.delete_env(:groupher_server, module)
        end
      end

      if endpoint, do: System.put_env(@endpoint, endpoint), else: System.delete_env(@endpoint)
    end)

    Req.Test.stub(__MODULE__, fn conn ->
      assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer fixture"]

      case {conn.method, conn.path_info} do
        {"POST", ["internal", "import", "status"]} ->
          {:ok, bytes, conn} = Plug.Conn.read_body(conn)
          request = Jason.decode!(bytes)

          [unit] =
            Enum.filter(Process.get(:running_units, []), &(&1.unit_id == request["unitId"]))

          assert request == %{
                   "jobId" => unit.job_id,
                   "phase" => "apply",
                   "attempt" => unit.attempt,
                   "planRevision" => unit.plan_revision,
                   "unitId" => unit.unit_id
                 }

          Req.Test.json(conn, %{instanceId: unit.instance_id, status: "running"})

        {"POST", ["internal", "import", "package-file"]} ->
          {:ok, bytes, conn} = Plug.Conn.read_body(conn)
          path = Jason.decode!(bytes)["path"]
          Plug.Conn.send_resp(conn, 200, Map.fetch!(Process.get(:package_files), path))

        {"PUT", ["internal", "assets", "docs-import", object]} ->
          {:ok, bytes, conn} = Plug.Conn.read_body(conn)
          Process.put({:image, object}, bytes)
          Plug.Conn.send_resp(conn, 201, "")

        {"GET", ["internal", "assets", "docs-import", object]} ->
          Plug.Conn.send_resp(conn, 200, Process.get({:image, object}))
      end
    end)
  end
end
