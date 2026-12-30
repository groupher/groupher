defmodule GroupherServer.CMS.Import.JobDispatchTest do
  use GroupherServer.TestMate, async: false

  alias CMS.Import.{Attempts, Datasets, Diagnostics, FlowHelpers, Sources, Staging}

  alias CMS.Import.Model.{
    Connection,
    ContentMapping,
    ImportSourceMapping,
    Job,
    MappingDetachment,
    MappingReview
  }

  alias CMS.Import.Model.{NavigationMapping, RetainedDecision}
  alias CMS.Model.{Article, ArticleEvent, ArticleWorkingCopy, CommunityAdmin, DocsTreeNode}
  alias CMS.Import.Model.Job.{Attempt, Body, Item, Target}
  alias GroupherServer.EventHub
  alias EventHub.Model.Event

  setup do
    {:ok, actor} = db_insert(:user)
    {:ok, community} = db_insert(:community)
    grant(actor, community)
    source = %{platform: "github", repo: "Acme/Docs", branch: "main", content_root: "docs"}
    input = %{command_id: Ecto.UUID.generate(), source: source}
    {:ok, actor: actor, community: community, input: input}
  end

  test "社区级命令重放只登记一个尝试及其事件，来源和发起人相互隔离", ctx do
    job = start(ctx)
    assert job.status == :analyzing
    assert job.targets == []
    assert job.plan_revision == 0
    assert start(ctx) == job
    row = Repo.get_by!(Job, hash_id: job.job_id)
    assert [%Attempt{attempt: 1, status: :pending}] = Repo.all_by(Attempt, job_id: row.id)
    assert [%Event{type: "doc_import_requested"}] = Repo.all_by(Event, operation_ref: job.job_id)
    assert Repo.all_by(Target, job_id: row.id) == []

    other_source = put_in(ctx.input.source.content_root, "guides")
    refute start(other_source).job_id == job.job_id
    {:ok, other} = db_insert(:user)
    grant(other, ctx.community)
    refute start(%{ctx | actor: other}).job_id == job.job_id
    assert {:error, :import_job_not_found} = CMS.doc_import_job(ctx.community, job.job_id, other)

    assert {:error, :import_job_not_found} =
             CMS.cancel_doc_import(ctx.community, job.job_id, other)
  end

  test "来源管理限定操作者和社区，按版本发起更新，断开拒绝在途任务并重放", ctx do
    first = start(ctx)
    assert {:ok, [source]} = Sources.list(ctx.community, ctx.actor)
    assert source.repo == "acme/docs"
    assert source.branch == "main"
    assert source.content_root == "docs"
    assert source.actions == ~w(check_updates adjust_mappings)
    assert source.mappings == []

    input = %{
      source_id: source.source_id,
      version: source.version,
      command_id: Ecto.UUID.generate()
    }

    {:ok, other} = db_insert(:user)
    grant(other, ctx.community)
    assert {:ok, []} = Sources.list(ctx.community, other)
    assert {:error, :import_job_not_found} = Sources.start(ctx.community, other, input)
    {:ok, another_site} = db_insert(:community)
    grant(ctx.actor, another_site)
    assert {:error, :import_job_not_found} = Sources.start(another_site, ctx.actor, input)
    grant(ctx.actor, ctx.community)
    assert {:error, :import_forbidden} = Sources.disconnect(ctx.community, ctx.actor, input)

    assert {:error, :import_intent_conflict} =
             Sources.start(ctx.community, ctx.actor, %{input | version: String.duplicate("0", 64)})

    callers =
      for _ <- 1..2 do
        Task.async(fn -> Sources.start(ctx.community, ctx.actor, input) end)
      end

    assert [{:ok, checked}, {:ok, checked}] = Task.await_many(callers)
    assert checked.job_id != first.job_id
    assert {:ok, ^checked} = Sources.start(ctx.community, ctx.actor, input)

    assert {:ok, %{source: %{repo: "acme/docs", branch: "main", content_root: "docs"}}} =
             CMS.claim_doc_import(principal(), key(checked, 1))

    simu_conn(:user, ctx.actor,
      passport: %{
        global: %{is_root: false, permissions: %{}},
        communities: %{
          ctx.community.slug => %{
            permissions: %{"doc.import" => true, "doc.queue.configure" => true}
          }
        },
        community_permissions: %{}
      }
    )

    disconnect = %{input | command_id: Ecto.UUID.generate()}

    assert {:error, :import_job_not_ready} =
             Sources.disconnect(ctx.community, ctx.actor, disconnect)

    for job <- [first, checked] do
      assert {:ok, _} = CMS.cancel_doc_import(ctx.community, job.job_id, ctx.actor)
    end

    assert {:ok, %{status: "disabled", actions: []} = disabled} =
             Sources.disconnect(ctx.community, ctx.actor, disconnect)

    assert {:ok, ^disabled} = Sources.disconnect(ctx.community, ctx.actor, disconnect)
    assert {:ok, [^disabled]} = Sources.list(ctx.community, ctx.actor)

    assert {:error, :import_intent_conflict} =
             Sources.disconnect(ctx.community, ctx.actor, %{
               disconnect
               | command_id: Ecto.UUID.generate()
             })

    assert {:error, :import_forbidden} = Sources.start(ctx.community, ctx.actor, input)

    assert {:error, :import_forbidden} =
             CMS.retry_doc_import(
               ctx.community,
               checked.job_id,
               ctx.actor,
               Ecto.UUID.generate(),
               String.duplicate("0", 64)
             )

    assert {:error, :import_forbidden} = CMS.start_doc_import(ctx.community, ctx.actor, ctx.input)
  end

  test "仅有效的未确认任务占用配额，过期任务拒绝领取", ctx do
    jobs =
      for _ <- 1..5, do: start(%{ctx | input: %{ctx.input | command_id: Ecto.UUID.generate()}})

    assert {:error, :import_quota_exceeded} =
             CMS.start_doc_import(ctx.community, ctx.actor, ctx.input)

    first = hd(jobs)
    row = Repo.get_by!(Job, hash_id: first.job_id)

    Repo.update!(
      Ecto.Changeset.change(row, expires_at: DateTime.add(DateTime.utc_now(:second), -1))
    )

    assert {:ok, %{status: :expired, actions: []}} =
             CMS.doc_import_job(ctx.community, first.job_id, ctx.actor)

    assert {:error, :import_attempt_stale} = CMS.claim_doc_import(principal(), key(first, 1))
    assert start(ctx).status == :analyzing
  end

  test "同实例恢复领取，失败重试后迟到回调与未知尝试均无写入", ctx do
    job = start(ctx)
    first = key(job, 1)

    assert {:ok, %{claimed: true, source: %{repo: "acme/docs"}} = claim} =
             CMS.claim_doc_import(principal(), first)

    assert {:ok, ^claim} = CMS.claim_doc_import(principal(), first)

    assert {:error, %{reason: :import_service_principal_invalid}} =
             CMS.claim_doc_import(principal("other"), first)

    assert {:error, :import_attempt_unknown} = CMS.claim_doc_import(principal(), key(job, 5))
    failure = Map.merge(first, %{error_code: "network", retryable: true})
    assert {:ok, %{status: :failed} = failed} = CMS.fail_doc_import(principal(), failure)
    assert {:ok, ^failed} = CMS.fail_doc_import(principal(), failure)
    assert byte_size(failed.retry_generation) == 64
    assert {:ok, ^failed} = CMS.doc_import_job(ctx.community, job.job_id, ctx.actor)
    command = Ecto.UUID.generate()

    assert {:ok, %{status: :analyzing} = restarted} =
             CMS.retry_doc_import(
               ctx.community,
               job.job_id,
               ctx.actor,
               command,
               failed.retry_generation
             )

    assert {:ok, ^restarted} =
             CMS.retry_doc_import(
               ctx.community,
               job.job_id,
               ctx.actor,
               command,
               failed.retry_generation
             )

    assert {:error, :import_attempt_stale} = CMS.fail_doc_import(principal(), failure)
    assert {:ok, %{claimed: true}} = CMS.claim_doc_import(principal(), key(job, 2))

    assert {:ok, second_failure} =
             CMS.fail_doc_import(
               principal(),
               Map.merge(
                 key(job, 2),
                 %{error_code: "network", retryable: true}
               )
             )

    refute second_failure.retry_generation == failed.retry_generation

    assert {:ok, %{status: :cancelled} = cancelled} =
             CMS.cancel_doc_import(ctx.community, job.job_id, ctx.actor)

    assert {:ok, ^cancelled} = CMS.cancel_doc_import(ctx.community, job.job_id, ctx.actor)
    assert {:error, :import_attempt_stale} = CMS.claim_doc_import(principal(), key(job, 2))
    assert Repo.aggregate(from(e in Event, where: e.operation_ref == ^job.job_id), :count) == 2
  end

  test "完成凭据与原始摘要绑定，改选保留前版且拒绝跨社区集合", ctx do
    FlowHelpers.secret()
    job = start(ctx)
    key = key(job, 1)
    assert {:ok, _} = CMS.claim_doc_import(principal(), key)
    receipt = FlowHelpers.receipt(key, FlowHelpers.dataset())

    assert {:error, :import_proof_invalid} =
             CMS.complete_doc_import(principal(), %{
               receipt
               | completion_proof: String.duplicate("0", 64)
             })

    assert {:ok, %{status: :reviewing} = reviewing} =
             CMS.complete_doc_import(principal(), receipt)

    assert {:ok, ^reviewing} = CMS.complete_doc_import(principal(), receipt)

    assert {:error, :import_proof_invalid} =
             CMS.complete_doc_import(principal(), %{receipt | manifest: receipt.manifest <> " "})

    assert {:error, :import_intent_conflict} =
             CMS.complete_doc_import(
               principal(),
               FlowHelpers.receipt(key, FlowHelpers.dataset(["changed"]))
             )

    {:ok, selected} = CMS.Docs.Collections.ensure_default(ctx.community)
    target = FlowHelpers.target(selected)
    first = FlowHelpers.selection(reviewing, [target])

    assert {:ok, %{plan_revision: 1} = changed} =
             CMS.select_doc_import_targets(ctx.community, job.job_id, ctx.actor, first)

    assert {:error, :import_intent_conflict} =
             CMS.select_doc_import_targets(ctx.community, job.job_id, ctx.actor, first)

    assert {:ok, %{payload: payload, plan_digest: digest}} =
             CMS.doc_import_plan(principal(), %{job_id: job.job_id, plan_revision: 1})

    assert Datasets.digest(payload) == digest

    assert {:ok, %{plan_revision: 2}} =
             CMS.select_doc_import_targets(
               ctx.community,
               job.job_id,
               ctx.actor,
               FlowHelpers.selection(changed, [%{target | target_key: "cloud"}])
             )

    assert {:error, :import_attempt_stale} =
             CMS.doc_import_plan(principal(), %{job_id: job.job_id, plan_revision: 1})

    {:ok, other} = db_insert(:community)
    {:ok, foreign} = CMS.Docs.Collections.ensure_default(other)

    assert {:error, :import_job_not_found} =
             CMS.select_doc_import_targets(ctx.community, job.job_id, ctx.actor, %{
               first
               | plan_revision: 2,
                 targets: [FlowHelpers.target(foreign)]
             })

    row = Repo.get_by!(Job, hash_id: job.job_id)
    assert row.plan_revision == 2
    assert Repo.aggregate(from(t in Target, where: t.job_id == ^row.id), :count) == 2
  end

  test "派发耗尽前未领取也能恢复，迟到领取不能推进", ctx do
    job = start(ctx)
    payload = %{job_id: job.job_id, phase: "analyze", attempt: 1, plan_revision: 0, unit_id: ""}

    assert {:ok, %{status: :failed, retryable: true} = failed} =
             Attempts.exhaust(payload, "import_dispatch_unavailable")

    assert {:ok, ^failed} = Attempts.exhaust(payload, "import_dispatch_unavailable")
    assert {:error, :import_attempt_stale} = CMS.claim_doc_import(principal(), key(job, 1))
  end

  test "归档只允许已授权的操作者和社区，声明相同来源不能代替上传凭据", ctx do
    secret = FlowHelpers.secret()
    ref = "import/uploads/#{Ecto.UUID.generate()}.zip"
    expiry = DateTime.utc_now(:second) |> DateTime.add(1800) |> DateTime.to_iso8601()
    digest = Datasets.digest("archive")
    fields = ["archive", ctx.community.id, ctx.actor.id, "manual", ref, digest, expiry]

    proof =
      :crypto.mac(:hmac, :sha256, secret, Jason.encode!(fields)) |> Base.encode16(case: :lower)

    upload = %{
      community_id: ctx.community.id,
      actor_id: ctx.actor.id,
      source_key: "manual",
      artifact_ref: ref,
      digest: digest,
      expires_at: expiry,
      proof: proof
    }

    assert {:error, :import_proof_invalid} =
             CMS.register_doc_import_archive(principal(), %{upload | source_key: "other"})

    assert {:ok, _} = CMS.register_doc_import_archive(principal(), upload)
    source = %{platform: "archive", source_key: "manual", artifact_ref: ref}
    input = %{ctx.input | source: source}
    {:ok, other} = db_insert(:user)
    grant(other, ctx.community)
    assert {:error, :import_forbidden} = CMS.start_doc_import(ctx.community, other, input)
    assert {:ok, job} = CMS.start_doc_import(ctx.community, ctx.actor, input)
    assert {:ok, %{source: %{digest: ^digest}}} = CMS.claim_doc_import(principal(), key(job, 1))
  end

  test "确认后同一实例恢复单元领取，旧尝试无法覆盖重试", ctx do
    FlowHelpers.secret()
    {:ok, site} = CMS.Docs.Collections.ensure_default(ctx.community)
    job = FlowHelpers.review(site, ctx.actor)
    selected = FlowHelpers.select(site, ctx.actor, job, [FlowHelpers.target(site)])
    [unit] = selected.plan["units"]

    command = %{
      plan_revision: selected.plan_revision,
      command_id: Ecto.UUID.generate(),
      decisions: []
    }

    assert {:ok, %{status: :processing}} =
             CMS.confirm_doc_import(site, job.job_id, ctx.actor, command)

    id = unit["unitId"]

    key = %{
      job_id: job.job_id,
      phase: "apply",
      attempt: 1,
      unit_id: id,
      plan_revision: 1,
      instance_id: "import-#{job.job_id}-apply-1-1-#{id}"
    }

    assert {:ok, %{claimed: true, dataset_digest: _, plan_digest: _} = claim} =
             CMS.claim_doc_import(principal(), key)

    assert {:ok, ^claim} = CMS.claim_doc_import(principal(), key)

    assert {:error, %{reason: :import_service_principal_invalid}} =
             CMS.claim_doc_import(principal("other"), key)

    fail = Map.merge(key, %{error_code: "upload_failed", retryable: true})
    assert {:ok, %{status: :failed} = failed} = CMS.fail_doc_import(principal(), fail)
    assert {:ok, ^failed} = CMS.fail_doc_import(principal(), fail)

    assert {:ok, %{status: :processing}} =
             CMS.retry_doc_import(
               site,
               job.job_id,
               ctx.actor,
               Ecto.UUID.generate(),
               failed.retry_generation
             )

    assert {:error, :import_attempt_stale} = CMS.fail_doc_import(principal(), fail)
  end

  test "失败任务换版重审，旧尝试和旧确认失效", ctx do
    FlowHelpers.secret()
    {:ok, site} = CMS.Docs.Collections.ensure_default(ctx.community)
    job = FlowHelpers.review(site, ctx.actor, FlowHelpers.dataset(["intro", "second"]))
    target = FlowHelpers.target(site)
    selected = FlowHelpers.select(site, ctx.actor, job, [target])

    command = %{
      plan_revision: selected.plan_revision,
      command_id: Ecto.UUID.generate(),
      decisions: []
    }

    assert {:ok, _} = CMS.confirm_doc_import(site, job.job_id, ctx.actor, command)
    [unit] = selected.plan["units"]
    id = unit["unitId"]

    key = %{
      job_id: job.job_id,
      phase: "apply",
      attempt: 1,
      unit_id: id,
      plan_revision: 1,
      instance_id: "import-#{job.job_id}-apply-1-1-#{id}"
    }

    assert {:ok, _} = CMS.claim_doc_import(principal(), key)
    failure = Map.merge(key, %{error_code: "import_intent_conflict", retryable: false})

    assert {:ok, %{status: :failed, actions: [:cancel, :select_targets]} = failed} =
             CMS.fail_doc_import(principal(), failure)

    skip = %{target_key: "desktop", content_key: "second", action: "skip"}
    next = FlowHelpers.select(site, ctx.actor, failed, [target], [skip])
    assert next.status == :reviewing
    assert next.plan_revision == 2
    assert next.error_code == nil
    assert {:error, :import_attempt_stale} = CMS.fail_doc_import(principal(), failure)

    assert {:error, :import_intent_conflict} =
             CMS.confirm_doc_import(site, job.job_id, ctx.actor, command)

    assert {:ok, %{status: :processing}} =
             CMS.confirm_doc_import(site, job.job_id, ctx.actor, %{
               plan_revision: 2,
               command_id: Ecto.UUID.generate(),
               decisions: [skip]
             })
  end

  test "GitHub 原映射须逐版确认，对象确认不能绕过正文冲突或授权", ctx do
    FlowHelpers.secret()
    grant_editor(ctx)
    {:ok, site} = CMS.Docs.Collections.ensure_default(ctx.community)
    target = FlowHelpers.target(site)
    original = mock_body_bag(mock_rich_text("Original"))
    dataset = put_in(FlowHelpers.dataset(), ["contents", Access.at(0), "identity"], "unresolved")
    copy = %{target_key: "desktop", content_key: "intro", action: "independentCopy"}
    decision = %{copy | action: "confirmMapping"}
    reviewed = FlowHelpers.review(site, ctx.actor, dataset)

    assert {:error, :import_intent_conflict} =
             CMS.select_doc_import_targets(
               site,
               reviewed.job_id,
               ctx.actor,
               FlowHelpers.selection(reviewed, [target], [decision])
             )

    first = FlowHelpers.select(site, ctx.actor, reviewed, [target], [copy])

    assert {:ok, _} =
             CMS.confirm_doc_import(site, first.job_id, ctx.actor, %{
               plan_revision: first.plan_revision,
               command_id: Ecto.UUID.generate(),
               decisions: [copy]
             })

    {key, _} = claim_selected(first, hd(first.plan["units"]))
    stage_pages(key, dataset, %{"intro" => original})
    assert {:ok, _} = CMS.apply_doc_import(principal(), key)

    mapping =
      Repo.get_by!(ContentMapping, collection_id: site.docs_collection_id, content_key: "intro")

    work = Repo.get_by!(ArticleWorkingCopy, article_id: mapping.article_id, scope_type: :default)

    reviewed = FlowHelpers.review(site, ctx.actor, dataset)
    blocked = FlowHelpers.select(site, ctx.actor, reviewed, [target])
    assert [%{"code" => "unresolvedIdentity"}] = blocked.plan["conflicts"]

    assert [%{"mappingConfirmation" => true, "articleId" => id}] =
             Enum.filter(blocked.plan["operations"], &(&1["contentKey"] == "intro"))

    assert id == mapping.article_id
    forced = %{decision | action: "confirmMappingUseSource"}

    assert {:error, :import_intent_conflict} =
             CMS.select_doc_import_targets(
               site,
               blocked.job_id,
               ctx.actor,
               FlowHelpers.selection(blocked, [target], [forced])
             )

    {:ok, other} = CMS.Docs.Collections.create(site, %{slug: "alternate", title: "Alternate"})
    moved = %{target | existing_collection_id: other.docs_collection_id}

    assert {:error, :import_intent_conflict} =
             CMS.select_doc_import_targets(
               site,
               blocked.job_id,
               ctx.actor,
               FlowHelpers.selection(blocked, [moved], [decision])
             )

    reviewed_again = FlowHelpers.select(site, ctx.actor, blocked, [target], [decision])
    assert reviewed_again.plan["conflicts"] == []
    assert Enum.all?(reviewed_again.plan["operations"], &(&1["operation"] == "skip"))

    assert {:error, :import_intent_conflict} =
             CMS.select_doc_import_targets(
               site,
               blocked.job_id,
               ctx.actor,
               FlowHelpers.selection(blocked, [target], [decision])
             )

    revoked = FlowHelpers.select(site, ctx.actor, reviewed_again, [target])
    assert [%{"code" => "unresolvedIdentity"}] = revoked.plan["conflicts"]

    assert {:error, :import_intent_conflict} =
             CMS.confirm_doc_import(site, revoked.job_id, ctx.actor, %{
               plan_revision: reviewed_again.plan_revision,
               command_id: Ecto.UUID.generate(),
               decisions: [decision]
             })

    assert Repo.get!(ContentMapping, mapping.id) == mapping

    page =
      Repo.get_by!(DocsTreeNode,
        collection_id: site.docs_collection_id,
        stage: :draft,
        doc_id: mapping.article_id
      )

    assert {:ok, queue} = CMS.DocTree.Publish.Queue.read(site)

    assert {:ok, _} =
             CMS.DocTree.Commands.UpdateWorkspaceNode.execute(
               site,
               queue.tree_lock_version,
               page.node_id,
               %{title: "Local page"},
               ctx.actor,
               Ecto.UUID.generate()
             )

    nav_source =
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
          Access.at(0),
          "title"
        ],
        "Source page"
      )

    nav = %{
      target_key: "desktop",
      source_collection_key: "manual",
      node_key: "intro",
      action: "useSource"
    }

    preview = FlowHelpers.review(site, ctx.actor, nav_source)
    blocked = FlowHelpers.select(site, ctx.actor, preview, [target])
    compared = FlowHelpers.select(site, ctx.actor, blocked, [target], [decision])

    assert [%{"code" => "divergentChanges", "dimension" => "navigation"}] =
             compared.plan["conflicts"]

    assert {:error, :import_intent_conflict} =
             CMS.select_doc_import_targets(
               site,
               compared.job_id,
               ctx.actor,
               FlowHelpers.selection(compared, [target], [forced, nav])
             )

    chosen = FlowHelpers.select(site, ctx.actor, compared, [target], [decision, nav])
    assert chosen.plan["conflicts"] == []

    assert [%{"contentDecision" => "skip", "navigationDecision" => "update"}] =
             Enum.filter(chosen.plan["operations"], &(&1["contentKey"] == "intro"))

    revoked = FlowHelpers.select(site, ctx.actor, chosen, [target], [nav])
    assert [%{"code" => "unresolvedIdentity"}] = revoked.plan["conflicts"]
    assert {:ok, _} = CMS.cancel_doc_import(site, revoked.job_id, ctx.actor)

    assert {:ok, queue} = CMS.DocTree.Publish.Queue.read(site)

    assert {:ok, _} =
             CMS.DocTree.Commands.UpdateWorkspaceNode.execute(
               site,
               queue.tree_lock_version,
               page.node_id,
               %{title: page.title},
               ctx.actor,
               Ecto.UUID.generate()
             )

    local = mock_body_bag(mock_rich_text("Local edit"))

    assert {:ok, _} =
             CMS.Articles.save_working_copy(
               Repo.get!(Article, mapping.article_id),
               site,
               work.id,
               %{body_bag: local},
               work.revision,
               ctx.actor,
               Ecto.UUID.generate()
             )

    changed =
      dataset
      |> put_in(["source", "revision"], String.duplicate("b", 40))
      |> put_in(
        ["contents", Access.at(0), "normalizedContentDigest"],
        Datasets.digest("source changed")
      )

    reviewed = FlowHelpers.review(site, ctx.actor, changed)
    blocked = FlowHelpers.select(site, ctx.actor, reviewed, [target])
    compared = FlowHelpers.select(site, ctx.actor, blocked, [target], [decision])
    assert [%{"code" => "divergentChanges"}] = compared.plan["conflicts"]

    assert {:error, :import_job_not_ready} =
             CMS.confirm_doc_import(site, compared.job_id, ctx.actor, %{
               plan_revision: compared.plan_revision,
               command_id: Ecto.UUID.generate(),
               decisions: [decision]
             })

    keep = %{decision | action: "confirmMappingKeepLocal"}
    chosen = FlowHelpers.select(site, ctx.actor, compared, [target], [keep])
    assert chosen.plan["conflicts"] == []

    assert [%{"contentDecision" => "keepLocal"}] =
             Enum.filter(chosen.plan["operations"], &(&1["contentKey"] == "intro"))

    command = %{
      plan_revision: chosen.plan_revision,
      command_id: Ecto.UUID.generate(),
      decisions: [keep]
    }

    assert {:error, :import_intent_conflict} =
             CMS.confirm_doc_import(site, chosen.job_id, ctx.actor, %{
               command
               | decisions: [forced]
             })

    assert {:ok, _} = CMS.confirm_doc_import(site, chosen.job_id, ctx.actor, command)
    {key, _} = claim_selected(chosen, hd(chosen.plan["units"]))
    revoke_editor(ctx)
    assert {:error, :import_forbidden} = CMS.apply_doc_import(principal(), key)
    grant_editor(ctx)
    assert {:ok, %{"articles" => %{}}} = CMS.apply_doc_import(principal(), key)
    assert Repo.get!(ContentMapping, mapping.id) == mapping
    assert Repo.preload(Repo.get!(ArticleWorkingCopy, work.id), :body).body.json == local.json
    assert length(Repo.all_by(ContentMapping, collection_id: site.docs_collection_id)) == 1
  end

  test "重导只更新发生变化的链接正文，混合保留按提交后的事实重放", ctx do
    FlowHelpers.secret()
    {:ok, site} = CMS.Docs.Collections.ensure_default(ctx.community)
    data = link_source(FlowHelpers.dataset(["intro", "guide"]), "Original")
    target = FlowHelpers.target(site)
    first = review_target(site, ctx.actor, data, target)
    {key, claim} = confirm_unit(site, ctx.actor, first, hd(first.plan["units"]))
    href = hd(claim.references["intro"]["links"])["href"]
    intro = linked_bag("Original", href)
    stage_pages(key, data, %{"intro" => intro, "guide" => mock_body_bag(mock_rich_text("Guide"))})
    assert {:ok, created} = CMS.DocTree.Workflows.Import.apply(principal(), key)
    assert map_size(created["articles"]) == 2

    [guide, page] =
      Repo.all(
        from(m in ContentMapping,
          where: m.collection_id == ^site.docs_collection_id,
          order_by: m.content_key
        )
      )

    first_job = Repo.get_by!(Job, hash_id: first.job_id)
    assert page.baseline["datasetDigest"] == first_job.dataset_digest
    assert page.baseline["baseRef"] == first_job.dataset_ref <> ":contents/intro.json"
    assert page.baseline["localDigest"] == Datasets.digest(intro.json)
    refute page.baseline["localDigest"] == page.baseline["normalizedContentDigest"]

    same = put_in(data, ["source", "revision"], String.duplicate("b", 40))
    reviewed = FlowHelpers.review(site, ctx.actor, same)
    selection = FlowHelpers.selection(reviewed, [target])

    assert {:error, :import_forbidden} =
             CMS.select_doc_import_targets(site, reviewed.job_id, ctx.actor, selection)

    grant_editor(ctx)
    original = FlowHelpers.select(site, ctx.actor, reviewed, [target])
    assert Enum.all?(original.plan["operations"], &(&1["operation"] == "skip"))

    comparison =
      Enum.find(original.plan["operations"], &(&1["contentKey"] == "intro"))["comparison"]

    assert comparison["body"]["base"] == comparison["body"]["local"]
    assert comparison["body"]["source"] == comparison["body"]["local"]
    assert comparison["assets"] == %{"base" => %{}, "source" => %{}, "local" => %{}}
    assert comparison["navigation"]["base"] == comparison["navigation"]["local"]
    refute Jason.encode!(comparison) =~ "baseRef"
    assert {:ok, [%{mappings: [mapping]}]} = Sources.list(site, ctx.actor)
    assert mapping.collection_id == site.docs_collection_id
    assert mapping.source_collection_key == "manual"
    assert mapping.source_revision == data["source"]["revision"]
    assert %DateTime{} = mapping.synced_at
    preview = %{job_id: original.job_id, plan_revision: original.plan_revision}
    assert {:ok, frozen} = CMS.doc_import_plan(principal(), preview)
    revoke_editor(ctx)
    assert {:error, :import_forbidden} = CMS.doc_import_plan(principal(), preview)
    grant_editor(ctx)
    assert {:ok, ^frozen} = CMS.doc_import_plan(principal(), preview)
    {key, _} = confirm_unit(site, ctx.actor, original, hd(original.plan["units"]))

    assert {:ok, %{"articles" => %{}} = receipt} =
             CMS.DocTree.Workflows.Import.apply(principal(), key)

    assert Repo.get!(ContentMapping, page.id) == page
    assert Repo.get!(ContentMapping, guide.id) == guide
    assert {:ok, [%{mappings: [synced]}]} = Sources.list(site, ctx.actor)
    assert synced.source_revision == same["source"]["revision"]
    assert synced.synced_at == Repo.get_by!(Job, hash_id: original.job_id).completed_at
    revoke_editor(ctx)
    assert {:error, :import_forbidden} = CMS.doc_import_job(site, original.job_id, ctx.actor)
    assert {:error, :import_forbidden} = CMS.DocTree.Workflows.Import.apply(principal(), key)
    assert {:ok, []} = Sources.list(site, ctx.actor)
    other = put_in(ctx.input.source.content_root, "guides")
    assert {:ok, _} = CMS.start_doc_import(site, ctx.actor, other.input)
    assert {:ok, [%{content_root: "guides", mappings: []}]} = Sources.list(site, ctx.actor)

    replay = %{
      FlowHelpers.start_input()
      | command_id: Repo.get_by!(Job, hash_id: original.job_id).command_id
    }

    assert {:error, :import_forbidden} = CMS.start_doc_import(site, ctx.actor, replay)
    grant_editor(ctx)
    assert {:ok, ^receipt} = CMS.DocTree.Workflows.Import.apply(principal(), key)

    changed = link_source(data, "New source")
    selected = review_target(site, ctx.actor, changed, target)

    assert [%{"contentKey" => "intro"}] =
             Enum.filter(selected.plan["operations"], &(&1["contentDecision"] == "update"))

    {key, _} = confirm_unit(site, ctx.actor, selected, hd(selected.plan["units"]))
    stage_pages(key, changed, %{"intro" => linked_bag("New source", href)})
    assert {:ok, updated} = CMS.DocTree.Workflows.Import.apply(principal(), key)
    assert Map.keys(updated["articles"]) == [page.article_id]
    assert Repo.get!(ContentMapping, guide.id) == guide
    assert length(Repo.all_by(ArticleEvent, article_id: guide.article_id)) == 1

    page = Repo.get!(ContentMapping, page.id)
    updated_job = Repo.get_by!(Job, hash_id: selected.job_id)
    assert page.baseline["datasetDigest"] == updated_job.dataset_digest
    refute page.baseline["datasetDigest"] == first_job.dataset_digest
    work = Repo.get_by!(ArticleWorkingCopy, article_id: page.article_id, scope_type: :default)
    local = mock_body_bag(mock_rich_text("Local edit"))

    assert {:ok, _} =
             CMS.Articles.save_working_copy(
               Repo.get!(Article, page.article_id),
               site,
               work.id,
               %{body_bag: local},
               work.revision,
               ctx.actor,
               Ecto.UUID.generate()
             )

    titled =
      put_in(
        changed,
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
        "Renamed"
      )

    selected = review_target(site, ctx.actor, titled, target)

    assert [%{"contentDecision" => "keepLocal", "navigationDecision" => "update"} = operation] =
             Enum.filter(selected.plan["operations"], &(&1["contentKey"] == "intro"))

    {key, _} = confirm_unit(site, ctx.actor, selected, hd(selected.plan["units"]))
    assert {:ok, %{"articles" => %{}}} = CMS.DocTree.Workflows.Import.apply(principal(), key)
    saved = Repo.get!(ContentMapping, page.id)

    assert saved.baseline ==
             Map.put(page.baseline, "navigationDigest", operation["navigationDigest"])

    assert saved.baseline["datasetDigest"] == updated_job.dataset_digest

    refute saved.baseline["datasetDigest"] ==
             Repo.get_by!(Job, hash_id: selected.job_id).dataset_digest

    node = Repo.get_by!(DocsTreeNode, doc_id: page.article_id, stage: :draft)
    assert node.title == "Renamed"
    navigation = Repo.get_by!(NavigationMapping, tree_node_id: node.node_id)
    assert navigation.navigation_digest == operation["navigationDigest"]

    assert %{
             "title" => "Renamed",
             "nodeKey" => "intro",
             "parentKey" => "group",
             "index" => 0,
             "pinIndex" => nil,
             "hidden" => false,
             "unlisted" => false
           } =
             navigation.navigation_baseline

    assert %{"contentDecision" => "keepLocal", "navigationDecision" => "update"} ==
             operation["retained"]

    proof = Repo.get_by!(RetainedDecision, content_mapping_id: page.id).fingerprint
    assert proof["binding"]["mappingRevision"] == saved.revision
    assert proof["binding"]["local"]["navigationDigest"] == operation["navigationDigest"]
    assert proof["binding"]["local"]["localDigest"] == Datasets.digest(local.json)
    next = review_target(site, ctx.actor, titled, target)

    assert [%{"contentDecision" => "keepLocal", "navigationDecision" => "skip"}] =
             Enum.filter(next.plan["operations"], &(&1["contentKey"] == "intro"))
  end

  test "失败后原样带回已完成的目标，换版只重算剩余目标", ctx do
    FlowHelpers.secret()
    {:ok, site} = CMS.Docs.Collections.ensure_default(ctx.community)
    {:ok, sdk} = CMS.Docs.Collections.create(site, %{slug: "sdk", title: "SDK"})
    targets = [FlowHelpers.target(site), FlowHelpers.target(sdk, "sdk")]
    reviewed = FlowHelpers.review(site, ctx.actor)
    selected = FlowHelpers.select(site, ctx.actor, reviewed, targets)

    command = %{
      plan_revision: selected.plan_revision,
      command_id: Ecto.UUID.generate(),
      decisions: []
    }

    assert {:ok, _} = CMS.confirm_doc_import(site, reviewed.job_id, ctx.actor, command)
    [desktop, independent] = selected.plan["units"]
    {sdk_key, _} = claim_selected(selected, independent)
    {old, _} = claim_selected(selected, desktop)

    stage_pages(sdk_key, FlowHelpers.dataset(), %{"intro" => mock_body_bag(mock_rich_text("SDK"))})

    assert {:ok, receipt} = CMS.DocTree.Workflows.Import.apply(principal(), sdk_key)
    [id] = Map.keys(receipt["articles"])
    events = Repo.all_by(ArticleEvent, article_id: id)

    failure =
      Map.drop(old, [:dataset_digest, :plan_digest])
      |> Map.merge(%{error_code: "network", retryable: true})

    assert {:ok, failed} = CMS.fail_doc_import(principal(), failure)

    changed = List.update_at(targets, 1, &%{&1 | source_collection_keys: ["other"]})

    assert {:error, :import_intent_conflict} =
             CMS.select_doc_import_targets(
               site,
               failed.job_id,
               ctx.actor,
               FlowHelpers.selection(failed, changed)
             )

    skip = %{target_key: "desktop", content_key: "intro", action: "skip"}

    assert {:error, :import_forbidden} =
             CMS.select_doc_import_targets(
               site,
               failed.job_id,
               ctx.actor,
               FlowHelpers.selection(failed, targets, [skip])
             )

    grant_editor(ctx)
    next = FlowHelpers.select(site, ctx.actor, failed, targets, [skip])
    assert [%{"targetKeys" => ["desktop"]}] = next.plan["units"]
    assert next.unit_receipts[independent["unitId"]] == receipt
    assert next.completed_units == [independent]
    assert {:error, :import_attempt_stale} = CMS.DocTree.Workflows.Import.apply(principal(), old)
    assert Repo.all_by(ArticleEvent, article_id: id) == events

    assert [%{article_id: ^id}] =
             Repo.all_by(ContentMapping, collection_id: sdk.docs_collection_id)
  end

  test "处理中任务过期不可执行，取消清理暂存但保留已成功结果", ctx do
    job = start(ctx)
    row = Repo.get_by!(Job, hash_id: job.job_id)
    unit_id = Ecto.UUID.generate()
    completed = [%{"unitId" => Ecto.UUID.generate(), "targetKeys" => ["done"]}]

    result = %{
      "completedUnits" => completed,
      "unitReceipts" => %{hd(completed)["unitId"] => %{"status" => "completed"}}
    }

    now = DateTime.utc_now(:second)

    row =
      Repo.update!(
        Ecto.Changeset.change(row,
          status: :processing,
          result: result,
          expires_at: DateTime.add(now, -1)
        )
      )

    assert {:ok, %{status: :expired, actions: [], completed_units: ^completed}} =
             CMS.doc_import_job(ctx.community, job.job_id, ctx.actor)

    Repo.update!(Ecto.Changeset.change(row, expires_at: DateTime.add(now, 120)))

    item =
      Repo.insert!(%Item{
        job_id: row.id,
        plan_revision: 1,
        unit_id: unit_id,
        content_key: "pending",
        source_digest: Datasets.digest("source"),
        content_status: :ready
      })

    Repo.insert!(%Body{
      job_id: row.id,
      job_item_id: item.id,
      body_bag: %{},
      body_hash: Datasets.digest("body"),
      body_size_bytes: 2
    })

    assert {:ok, %{status: :cancelled, completed_units: ^completed}} =
             CMS.cancel_doc_import(ctx.community, job.job_id, ctx.actor)

    assert Repo.all_by(Body, job_id: row.id) == []
    assert Repo.get!(Job, row.id).result == result
  end

  test "历史映射仅阻断同来源与目标，不能用跳过或新连接绕过", ctx do
    FlowHelpers.secret()
    {:ok, desktop} = CMS.Docs.Collections.ensure_default(ctx.community)
    {:ok, cloud} = CMS.Docs.Collections.create(ctx.community, %{slug: "cloud", title: "Cloud"})
    {connection, legacy} = historical_mapping(ctx, desktop, Ecto.UUID.generate())
    reviewed = FlowHelpers.review(desktop, ctx.actor)
    row = Repo.get_by!(Job, hash_id: reviewed.job_id)
    refute row.connection_id == connection.id
    target = FlowHelpers.target(desktop)
    selected = FlowHelpers.select(desktop, ctx.actor, reviewed, [target])

    assert [
             %{
               "code" => "legacyMappingReview",
               "targetKey" => "desktop",
               "resolution" => "reviewMapping",
               "contentKey" => nil
             }
           ] = selected.plan["conflicts"]

    skip = %{target_key: "desktop", content_key: "intro", action: "skip"}
    skipped = FlowHelpers.select(desktop, ctx.actor, selected, [target], [skip])
    assert [%{"code" => "legacyMappingReview"}] = skipped.plan["conflicts"]

    assert {:error, :import_intent_conflict} =
             CMS.Import.MappingReviews.verify(row, [desktop.docs_collection_id])

    assert {:ok, :pass} = CMS.Import.MappingReviews.verify(row, [cloud.docs_collection_id])
    independent = FlowHelpers.select(desktop, ctx.actor, skipped, [FlowHelpers.target(cloud)])
    assert independent.plan["conflicts"] == []
    assert Repo.get!(ImportSourceMapping, legacy.id) == legacy
  end

  test "有权人员显式解除单条映射，保留原文和审计，原命令只重放回执", ctx do
    FlowHelpers.secret()
    {:ok, site} = CMS.Docs.Collections.ensure_default(ctx.community)
    {_, article, _, _} = mock_article(:doc, site, ctx.actor)
    {_, legacy} = historical_mapping(ctx, site, article.id)
    selector = %{collection_id: site.docs_collection_id, legacy_mapping_id: legacy.id}
    {:ok, other} = db_insert(:user)
    assert {:error, _} = CMS.review_doc_import_mapping(ctx.community, other, selector)

    simu_conn(:user, ctx.actor,
      passport: %{
        global: %{is_root: false, permissions: %{}},
        communities: %{
          site.slug => %{
            permissions: %{
              "doc.import" => true,
              "doc.queue.configure" => true,
              "doc.queue.write" => true
            }
          }
        },
        community_permissions: %{}
      }
    )

    assert {:ok, %{evidence: evidence, evidence_digest: digest}} =
             CMS.review_doc_import_mapping(ctx.community, ctx.actor, selector)

    assert evidence["articleId"] == article.id
    assert evidence["externalRef"] == "manual/intro"
    assert evidence["collectionId"] == site.docs_collection_id
    assert is_integer(evidence["bindingInstanceId"])

    command =
      Map.merge(selector, %{
        action: :detach,
        evidence_digest: digest,
        command_id: Ecto.UUID.generate(),
        reason: "无法核实原始来源与正文基线"
      })

    assert {:error, :import_intent_conflict} =
             CMS.detach_doc_import_mapping(ctx.community, ctx.actor, %{
               command
               | evidence_digest: String.duplicate("0", 64)
             })

    assert {:error, _} = CMS.detach_doc_import_mapping(ctx.community, other, command)

    assert {:error, _} =
             CMS.detach_doc_import_mapping(ctx.community, ctx.actor, %{
               command
               | collection_id: Ecto.UUID.generate()
             })

    assert Repo.get(MappingDetachment, legacy.id) == nil
    reviewed = FlowHelpers.review(site, ctx.actor)
    target = FlowHelpers.target(site)
    blocked = FlowHelpers.select(site, ctx.actor, reviewed, [target])
    assert [%{"code" => "legacyMappingReview"}] = blocked.plan["conflicts"]
    assert {:ok, receipt} = CMS.detach_doc_import_mapping(ctx.community, ctx.actor, command)
    assert receipt.actor_id == ctx.actor.id
    assert receipt.evidence == evidence
    assert receipt.reason == command.reason
    assert {:ok, ^receipt} = CMS.detach_doc_import_mapping(ctx.community, ctx.actor, command)

    assert {:error, :import_intent_conflict} =
             CMS.detach_doc_import_mapping(ctx.community, ctx.actor, %{command | reason: "改写原因"})

    assert {:error, :import_intent_conflict} =
             CMS.detach_doc_import_mapping(ctx.community, ctx.actor, %{
               command
               | command_id: Ecto.UUID.generate()
             })

    assert Repo.get!(MappingDetachment, legacy.id) == receipt
    assert Repo.get!(ImportSourceMapping, legacy.id) == legacy
    assert Repo.get!(CMS.Model.Article, article.id)

    assert {:error, :import_job_not_ready} =
             CMS.confirm_doc_import(site, blocked.job_id, ctx.actor, %{
               plan_revision: blocked.plan_revision,
               command_id: Ecto.UUID.generate(),
               decisions: []
             })

    next = FlowHelpers.select(site, ctx.actor, blocked, [target])
    assert next.plan["conflicts"] == []
    assert Repo.all_by(CMS.Import.Model.ContentMapping, article_id: article.id) == []
    assert {:error, _} = CMS.detach_doc_import_mapping(ctx.community, other, command)
  end

  test "原生包图片诊断按已验证的正文位置去重，独立目标分别跳过" do
    diagnostic = %{"code" => "unsupported_image", "level" => "error", "path" => "pages/a.json.0"}
    manifest = %{FlowHelpers.dataset() | "diagnostics" => [diagnostic]}

    blocker = %{
      "path" => diagnostic["path"],
      "sourcePath" => "pages/a.json",
      "contentKey" => "intro"
    }

    row = %{
      "nodeType" => "page",
      "sourceCollectionKey" => "manual",
      "nodeKey" => "intro",
      "contentKey" => "intro",
      "targetKey" => "a",
      "decision" => "skip"
    }

    plan = %{
      "units" => [%{"unitId" => "b1", "targetKeys" => ["b"]}],
      "operations" => [row, %{row | "targetKey" => "b", "decision" => nil}]
    }

    assert [
             %{
               "resolution" => "skip",
               "path" => "pages/a.json",
               "unitId" => "b1",
               "targetKey" => "b"
             }
           ] =
             Diagnostics.conflicts(manifest, [blocker], plan)

    assert [] == Diagnostics.conflicts(manifest, [blocker], %{plan | "operations" => []})
    assert [%{"resolution" => "fixSource"}] = Diagnostics.conflicts(manifest, [], plan)
  end

  test "来源正文错误按目标定位，跳过后重新检查依赖", ctx do
    FlowHelpers.secret()
    {:ok, site} = CMS.Docs.Collections.ensure_default(ctx.community)
    bad = "docs/bad.md"

    diagnostic = %{
      "level" => "error",
      "code" => "unsupported_markdown",
      "sourceRef" => bad,
      "message" => "https://example.org/?secret=hidden"
    }

    dataset = FlowHelpers.dataset(["intro", bad])
    dataset = put_in(dataset, ["contents", Access.at(0), "links"], [%{"contentKey" => bad}])
    reviewed = FlowHelpers.review(site, ctx.actor, %{dataset | "diagnostics" => [diagnostic]})
    target = FlowHelpers.target(site)
    selected = FlowHelpers.select(site, ctx.actor, reviewed, [target])
    [unit] = selected.plan["units"]

    assert [
             %{
               "code" => "unsupported_markdown",
               "targetKey" => "desktop",
               "contentKey" => ^bad,
               "nodeKey" => ^bad,
               "sourceCollectionKey" => "manual",
               "path" => ^bad,
               "resolution" => "skip",
               "unitId" => unit_id
             }
           ] = selected.plan["conflicts"]

    assert unit_id == unit["unitId"]
    refute Jason.encode!(selected.plan) =~ "secret=hidden"

    skip = %{target_key: "desktop", content_key: bad, action: "skip"}
    next = FlowHelpers.select(site, ctx.actor, selected, [target], [skip])
    assert [%{"code" => "unresolvedReference", "contentKey" => "intro"}] = next.plan["conflicts"]

    skipped =
      FlowHelpers.select(site, ctx.actor, next, [target], [skip, %{skip | content_key: "intro"}])

    assert skipped.plan["conflicts"] == []
  end

  test "锚点错误只阻断来源正文，跳过后兄弟页仍可执行且剩余引用重新检查", ctx do
    FlowHelpers.secret()
    {:ok, site} = CMS.Docs.Collections.ensure_default(ctx.community)
    target = FlowHelpers.target(site)
    page = "docs/guide.md"

    diagnostics =
      for code <- ~w(unresolved_anchor ambiguous_anchor) do
        %{
          "code" => code,
          "level" => "error",
          "sourceRef" => page,
          "message" => "docs/index.md#missing"
        }
      end

    warnings = [
      %{"code" => "draft_page", "level" => "warning", "sourceRef" => "docs/index.md"},
      %{
        "code" => "unsupported_dynamic_config",
        "level" => "warning",
        "sourceRef" => "https://host/?token=secret"
      }
    ]

    dataset = %{
      FlowHelpers.dataset([page, "docs/index.md"])
      | "diagnostics" => diagnostics ++ warnings
    }

    job = FlowHelpers.review(site, ctx.actor, dataset)
    selected = FlowHelpers.select(site, ctx.actor, job, [target])
    [unit] = selected.plan["units"]

    assert [
             %{
               "code" => "draft_page",
               "path" => "docs/index.md",
               "targetKey" => "desktop",
               "sourceCollectionKey" => "manual",
               "nodeKey" => "docs/index.md"
             },
             %{
               "code" => "unsupported_dynamic_config",
               "path" => nil,
               "targetKey" => nil,
               "sourceCollectionKey" => nil,
               "nodeKey" => nil
             }
           ] = selected.plan["warnings"]

    assert FlowHelpers.frozen(selected).plan["warnings"] == selected.plan["warnings"]

    assert Enum.map(selected.plan["conflicts"], & &1["code"]) ==
             ~w(unresolved_anchor ambiguous_anchor)

    for issue <- selected.plan["conflicts"] do
      assert %{
               "path" => ^page,
               "targetKey" => "desktop",
               "sourceCollectionKey" => "manual",
               "contentKey" => ^page,
               "nodeKey" => ^page,
               "resolution" => "skip"
             } = issue

      assert issue["unitId"] == unit["unitId"]
    end

    skip = %{target_key: "desktop", content_key: page, action: "skip"}
    next = FlowHelpers.select(site, ctx.actor, selected, [target], [skip])
    assert next.plan["conflicts"] == []

    assert [%{"contentKey" => "docs/index.md"}] =
             Enum.filter(next.plan["operations"], &(&1["contentDecision"] == "create"))

    assert {:ok, %{status: :processing}} =
             CMS.confirm_doc_import(site, next.job_id, ctx.actor, %{
               plan_revision: next.plan_revision,
               command_id: Ecto.UUID.generate(),
               decisions: [skip]
             })

    linked = put_in(dataset, ["contents", Access.at(1), "links"], [%{"contentKey" => page}])
    reviewed = FlowHelpers.review(site, ctx.actor, linked)
    blocked = FlowHelpers.select(site, ctx.actor, reviewed, [target], [skip])

    assert [
             %{
               "code" => "unresolvedReference",
               "contentKey" => "docs/index.md",
               "reference" => %{"contentKey" => ^page}
             }
           ] =
             blocked.plan["conflicts"]

    assert {:error, :import_job_not_ready} =
             CMS.confirm_doc_import(site, blocked.job_id, ctx.actor, %{
               plan_revision: blocked.plan_revision,
               command_id: Ecto.UUID.generate(),
               decisions: [skip]
             })
  end

  test "MkDocs 图标链接按正文定位，排除原因只公开受控分类", ctx do
    FlowHelpers.secret()
    {:ok, site} = CMS.Docs.Collections.ensure_default(ctx.community)
    page = "docs/getting-started.md"

    diagnostic = fn level, code, ref, message ->
      %{"level" => level, "code" => code, "sourceRef" => ref, "message" => message}
    end

    errors =
      for code <- ~w(missing_icon_link unsupported_icon_link) do
        diagnostic.("error", code, page, "img/icon.ico")
      end

    warnings = [
      diagnostic.("warning", "unsupported_attribute", page, "attribute"),
      diagnostic.("warning", "excluded_source", "docs/hidden.md", "hidden"),
      diagnostic.("warning", "excluded_source", "docs/other.md", "secret=private")
    ]

    data = %{FlowHelpers.dataset([page, "docs/index.md"]) | "diagnostics" => errors ++ warnings}
    reviewed = FlowHelpers.review(site, ctx.actor, data)
    target = FlowHelpers.target(site)
    selected = FlowHelpers.select(site, ctx.actor, reviewed, [target])

    assert Enum.map(selected.plan["conflicts"], & &1["code"]) ==
             ~w(missing_icon_link unsupported_icon_link)

    assert Enum.all?(
             selected.plan["conflicts"],
             &(&1["resolution"] == "skip" and &1["path"] == page)
           )

    assert [
             %{"code" => "unsupported_attribute", "nodeKey" => ^page},
             %{"code" => "excluded_source", "reason" => "hidden"},
             %{"code" => "excluded_source", "reason" => "unknown"}
           ] = selected.plan["warnings"]

    refute Jason.encode!(selected.plan) =~ "secret=private"
    skip = %{target_key: "desktop", content_key: page, action: "skip"}
    next = FlowHelpers.select(site, ctx.actor, selected, [target], [skip])
    assert next.plan["conflicts"] == []

    assert [%{"contentKey" => "docs/index.md"}] =
             Enum.filter(next.plan["operations"], &(&1["contentDecision"] == "create"))

    invalid = [
      diagnostic.("error", "missing_icon_link", "../bad.md", "private"),
      diagnostic.("error", "unsupported_icon_link", "mkdocs.yml", "private"),
      diagnostic.("error", "unknown_safety_issue", page, "private")
    ]

    job = FlowHelpers.review(site, ctx.actor, %{data | "diagnostics" => invalid})
    blocked = FlowHelpers.select(site, ctx.actor, job, [target], [skip])
    assert length(blocked.plan["conflicts"]) == 3

    assert Enum.all?(
             blocked.plan["conflicts"],
             &(&1["resolution"] == "fixSource" and is_nil(&1["targetKey"]))
           )
  end

  test "导航锚点与不安全正文路径维持全局阻断", ctx do
    FlowHelpers.secret()
    {:ok, site} = CMS.Docs.Collections.ensure_default(ctx.community)
    unsafe = "../outside.md"
    dataset = FlowHelpers.dataset([unsafe, "docs/guide.md"])
    dataset = put_in(dataset, ["contents", Access.at(0), "bodyRef"], "contents/unsafe.json")

    diagnostics = [
      %{"level" => "error", "code" => "unresolved_anchor", "sourceRef" => "mkdocs.yml"},
      %{"level" => "error", "code" => "ambiguous_anchor", "sourceRef" => unsafe}
    ]

    job = FlowHelpers.review(site, ctx.actor, %{dataset | "diagnostics" => diagnostics})
    skip = %{target_key: "desktop", content_key: unsafe, action: "skip"}
    plan = FlowHelpers.select(site, ctx.actor, job, [FlowHelpers.target(site)], [skip]).plan

    assert [
             %{
               "code" => "unresolved_anchor",
               "path" => "mkdocs.yml",
               "resolution" => "fixSource",
               "contentKey" => nil
             },
             %{
               "code" => "ambiguous_anchor",
               "path" => nil,
               "resolution" => "fixSource",
               "contentKey" => nil
             }
           ] = plan["conflicts"]
  end

  test "全局导航及未知安全错误不能通过跳过正文解除", ctx do
    FlowHelpers.secret()
    {:ok, site} = CMS.Docs.Collections.ensure_default(ctx.community)

    diagnostics = [
      %{"level" => "error", "code" => "ambiguous_route", "sourceRef" => "intro"},
      %{"level" => "error", "code" => "unsafe_url", "sourceRef" => "https://host/?token=123"}
    ]

    reviewed =
      FlowHelpers.review(site, ctx.actor, %{FlowHelpers.dataset() | "diagnostics" => diagnostics})

    skip = %{target_key: "desktop", content_key: "intro", action: "skip"}
    selected = FlowHelpers.select(site, ctx.actor, reviewed, [FlowHelpers.target(site)], [skip])

    assert [
             %{"code" => "ambiguous_route", "targetKey" => nil, "resolution" => "fixSource"},
             %{"code" => "unsupportedContent", "path" => nil, "contentKey" => nil}
           ] = selected.plan["conflicts"]

    refute Jason.encode!(selected.plan) =~ "token=123"
  end

  test "B 包两篇同名 intro 各自独立，setup 共享并优先解析本集合的节点", ctx do
    FlowHelpers.secret()
    {:ok, desktop} = CMS.Docs.Collections.ensure_default(ctx.community)
    {:ok, cloud} = CMS.Docs.Collections.create(ctx.community, %{slug: "cloud", title: "Cloud"})
    dataset = FlowHelpers.dataset(~w(desktop-intro cloud-intro setup))

    collections =
      for source <- ~w(desktop cloud) do
        [collection] = FlowHelpers.dataset(["#{source}-intro", "setup"])["collections"]

        collection =
          put_in(
            collection,
            ["tabs", Access.at(0), "groups", Access.at(0), "pages", Access.at(0), "nodeKey"],
            "intro"
          )

        %{collection | "sourceCollectionKey" => source, "slug" => source}
      end

    contents =
      for item <- dataset["contents"] do
        case item["contentKey"] do
          "setup" ->
            item

          key ->
            other = if key == "desktop-intro", do: "cloud", else: "desktop"

            links = [
              %{
                "sourceCollectionKey" => other,
                "nodeKey" => "intro",
                "contentKey" => "#{other}-intro"
              },
              %{"contentKey" => "setup"}
            ]

            %{item | "links" => links, "title" => "快速开始"}
        end
      end

    reviewed =
      FlowHelpers.review(desktop, ctx.actor, %{
        dataset
        | "contents" => contents,
          "collections" => collections
      })

    targets =
      for {site, source} <- [{desktop, "desktop"}, {cloud, "cloud"}] do
        %{FlowHelpers.target(site, source) | source_collection_keys: [source]}
      end

    decisions =
      for key <- ~w(cloud desktop), do: %{target_key: key, content_key: "setup", action: "share"}

    selected = FlowHelpers.select(desktop, ctx.actor, reviewed, targets, decisions)
    assert selected.plan["conflicts"] == []
    [unit] = selected.plan["units"]
    pages = Jason.decode!(FlowHelpers.frozen(selected).payload)["plan"]["operations"]
    pages = Enum.filter(pages, &(&1["nodeType"] == "page"))
    assert length(pages) == 4
    assert length(Enum.uniq_by(pages, & &1["plannedArticleId"])) == 3
    assert length(Enum.uniq_by(pages, & &1["plannedNodeId"])) == 4
    setup = Enum.filter(pages, &(&1["contentKey"] == "setup"))
    assert length(Enum.uniq_by(setup, & &1["plannedArticleId"])) == 1

    assert {:ok, _} =
             CMS.confirm_doc_import(desktop, reviewed.job_id, ctx.actor, %{
               plan_revision: 1,
               command_id: Ecto.UUID.generate(),
               decisions: decisions
             })

    id = unit["unitId"]

    key = %{
      job_id: reviewed.job_id,
      phase: "apply",
      attempt: 1,
      unit_id: id,
      plan_revision: 1,
      instance_id: "import-#{reviewed.job_id}-apply-1-1-#{id}"
    }

    assert {:ok, claim} = CMS.claim_doc_import(principal(), key)
    assert Enum.sort(Map.keys(claim.references)) == ~w(cloud-intro desktop-intro setup)

    for source <- ~w(desktop cloud) do
      refs = claim.references["#{source}-intro"]
      assert refs["sourceCollectionKey"] == source
      assert [intro, guide] = refs["links"]
      assert intro["sourceCollectionKey"] != source
      assert intro["nodeKey"] == "intro"
      assert guide["sourceCollectionKey"] == source
      assert guide["nodeKey"] == "setup"
      expected = Enum.find(setup, &(&1["sourceCollectionKey"] == source))
      assert URI.decode_query(URI.parse(guide["href"]).query)["node"] == expected["plannedNodeId"]
    end
  end

  test "领取只返回冻结目标的稳定节点路径，重复领取不重新分配身份", ctx do
    FlowHelpers.secret()
    {:ok, site} = CMS.Docs.Collections.ensure_default(ctx.community)
    link = %{"sourceCollectionKey" => "manual", "nodeKey" => "second", "contentKey" => "second"}
    dataset = FlowHelpers.dataset(["first", "second"])
    dataset = put_in(dataset, ["contents", Access.at(0), "links"], [link])
    reviewed = FlowHelpers.review(site, ctx.actor, dataset)
    selected = FlowHelpers.select(site, ctx.actor, reviewed, [FlowHelpers.target(site)])
    frozen = FlowHelpers.frozen(selected)
    assert frozen.plan == selected.plan
    internal = Jason.decode!(frozen.payload)["plan"]
    second = Enum.find(internal["operations"], &(&1["contentKey"] == "second"))
    assert is_binary(second["plannedArticleId"])
    assert is_binary(second["plannedNodeId"])

    assert {:ok, _} =
             CMS.confirm_doc_import(site, reviewed.job_id, ctx.actor, %{
               plan_revision: 1,
               command_id: Ecto.UUID.generate(),
               decisions: []
             })

    [unit] = selected.plan["units"]
    id = unit["unitId"]

    key = %{
      job_id: reviewed.job_id,
      phase: "apply",
      attempt: 1,
      unit_id: id,
      plan_revision: 1,
      instance_id: "import-#{reviewed.job_id}-apply-1-1-#{id}"
    }

    assert {:ok, claim} = CMS.claim_doc_import(principal(), key)
    assert {:ok, ^claim} = CMS.claim_doc_import(principal(), key)
    [destination] = claim.references["first"]["links"]
    assert Map.take(destination, Map.keys(link)) == link
    uri = URI.parse(destination["href"])
    assert URI.decode_query(uri.query)["node"] == second["plannedNodeId"]
    assert uri.path == "/#{ctx.community.slug}/doc"
    assert claim.references["second"]["links"] == []
    assert Repo.get(CMS.Model.Article, second["plannedArticleId"]) == nil
  end

  defp review_target(site, actor, data, target) do
    reviewed = FlowHelpers.review(site, actor, data)
    selected = FlowHelpers.select(site, actor, reviewed, [target])
    assert selected.plan["conflicts"] == []
    selected
  end

  defp confirm_unit(site, actor, selected, unit) do
    assert {:ok, _} =
             CMS.confirm_doc_import(site, selected.job_id, actor, %{
               plan_revision: selected.plan_revision,
               command_id: Ecto.UUID.generate(),
               decisions: []
             })

    claim_selected(selected, unit)
  end

  defp claim_selected(selected, unit) do
    id = unit["unitId"]
    rev = selected.plan_revision

    key = %{
      job_id: selected.job_id,
      phase: "apply",
      attempt: 1,
      unit_id: id,
      plan_revision: rev,
      instance_id: "import-#{selected.job_id}-apply-1-#{rev}-#{id}"
    }

    assert {:ok, claim} = CMS.claim_doc_import(principal(), key)
    {Map.merge(key, Map.take(claim, [:dataset_digest, :plan_digest])), claim}
  end

  defp link_source(data, text) do
    target = %{"contentKey" => "guide"}
    digest = Datasets.digest(linked_body(text, %{"target" => target}))

    update_in(data, ["contents", Access.at(0)], fn item ->
      %{item | "links" => [target], "normalizedContentDigest" => digest, "sourceDigest" => digest}
    end)
  end

  defp linked_bag(text, href), do: mock_body_bag(linked_body(text, %{"url" => href}))

  defp linked_body(text, ref) do
    link = Map.merge(%{"type" => "a", "children" => [%{"text" => "Guide"}]}, ref)
    Jason.encode!([%{"type" => "p", "children" => [%{"text" => text}, link]}])
  end

  defp stage_pages(key, data, bodies) do
    items =
      for content <- data["contents"], body = bodies[content["contentKey"]] do
        %{
          content_key: content["contentKey"],
          source_digest: content["sourceDigest"],
          body_bag: body |> Jason.encode!() |> Jason.decode!()
        }
      end

    assert {:ok, _} =
             Staging.stage(
               principal(),
               Map.merge(key, %{items: items, request_bytes: byte_size(Jason.encode!(items))})
             )
  end

  defp historical_mapping(ctx, desktop, article_id) do
    connection =
      Repo.insert!(%Connection{
        community_id: ctx.community.id,
        platform: :github,
        source_ref: "Acme/Docs",
        connection_key: "default",
        status: :active
      })

    now = DateTime.utc_now(:second)

    legacy =
      Repo.insert!(%ImportSourceMapping{
        connection_id: connection.id,
        community_id: ctx.community.id,
        collection_id: desktop.docs_collection_id,
        thread: :doc,
        external_ref: "manual/intro",
        thread_ref: article_id,
        source_version: "v1",
        source_hash: "source",
        groupher_hash: "local",
        last_checked_at: now,
        last_imported_at: now
      })

    Repo.insert!(%MappingReview{
      legacy_mapping_id: legacy.id,
      community_id: ctx.community.id,
      collection_id: desktop.docs_collection_id,
      platform: :github,
      source_ref: "acme/docs",
      reason: "missing_verified_identity_and_base"
    })

    {connection, legacy}
  end

  defp revoke_editor(ctx) do
    member = Repo.get_by!(CommunityAdmin, user_id: ctx.actor.id, community_id: ctx.community.id)
    assert member.permissions["doc.queue.write"]
    permissions = Map.delete(member.permissions, "doc.queue.write")
    updated = Repo.update!(CommunityAdmin.changeset(member, %{permissions: permissions}))
    assert updated.permissions["doc.import"]
    refute updated.permissions["doc.queue.write"]
  end

  defp grant_editor(ctx) do
    simu_conn(:user, ctx.actor,
      passport: %{
        global: %{is_root: false, permissions: %{}},
        communities: %{
          ctx.community.slug => %{permissions: %{"doc.import" => true, "doc.queue.write" => true}}
        },
        community_permissions: %{}
      }
    )
  end

  defp grant(actor, community) do
    simu_conn(:user, actor,
      passport: %{
        global: %{is_root: false, permissions: %{}},
        communities: %{community.slug => %{permissions: %{"doc.import" => true}}},
        community_permissions: %{}
      }
    )
  end

  defp start(ctx) do
    assert {:ok, job} = CMS.start_doc_import(ctx.community, ctx.actor, ctx.input)
    job
  end

  defp principal(subject \\ "service:import") do
    {:ok, principal} =
      CMS.build_import_service_principal(%{
        audience: "phoenix:import-api",
        subject: subject,
        token_id: Ecto.UUID.generate(),
        scopes: MapSet.new(["import:write"])
      })

    principal
  end

  defp key(job, number) do
    %{
      job_id: job.job_id,
      phase: "analyze",
      attempt: number,
      instance_id: "import-#{job.job_id}-analyze-#{number}"
    }
  end
end
