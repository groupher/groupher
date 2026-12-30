defmodule GroupherServer.CMS.Import.ConfirmationTest do
  use GroupherServer.TestMate, async: false
  import Ecto.Query

  alias CMS.DocTree.Workflows.Import
  alias CMS.Import.{FlowHelpers, Staging}
  alias CMS.Import.{Bindings, Confirmation, Datasets, Dispatch, Jobs, Mappings, Reconciliation}
  alias CMS.Import.Model.{CollectionMapping, ContentMapping, NavigationMapping}
  alias CMS.Model.DocsTreeNode
  alias Test.DocsPublicReadFixture
  alias CMS.Import.Model.{Connection, Dataset, Job, Plan}
  alias CMS.Import.Model.Job.{Attempt, Item, Target}
  alias GroupherServer.EventHub
  alias EventHub.Model.Event

  setup do
    {:ok, actor} = db_insert(:user)
    {:ok, community} = db_insert(:community)

    simu_conn(:user, actor,
      passport: %{
        global: %{is_root: false, permissions: %{}},
        communities: %{community.slug => %{permissions: %{"doc.import" => true}}},
        community_permissions: %{}
      }
    )

    connection =
      Repo.insert!(
        Connection.changeset(%Connection{}, %{
          community_id: community.id,
          platform: :github,
          source_ref: "acme/docs",
          connection_key: "test",
          status: :active
        })
      )

    collections =
      Enum.map(~w(desktop cloud), fn key ->
        %{"sourceCollectionKey" => key, "title" => key, "slug" => key, "tabs" => [], "pins" => []}
      end)

    manifest =
      Jason.encode!(%{
        "collections" => collections,
        "assets" => [],
        "contents" => [
          %{
            "contentKey" => "guide",
            "sourceDigest" => String.duplicate("a", 64),
            "links" => [],
            "assetKeys" => []
          }
        ]
      })

    job =
      Repo.insert!(
        Job.changeset(%Job{}, %{
          community_id: community.id,
          actor_id: actor.id,
          connection_id: connection.id,
          command_id: Ecto.UUID.generate(),
          source_info: %{"platform" => "github"},
          expires_at: DateTime.add(DateTime.utc_now(:second), 3600),
          status: :reviewing,
          plan_revision: 1,
          dataset_digest: Datasets.digest(manifest)
        })
      )

    Repo.insert!(%Dataset{job_id: job.id, manifest: manifest, blockers: []})

    targets =
      for key <- ~w(desktop cloud) do
        {:ok, site} = CMS.Docs.Collections.create(community, %{title: key, slug: key})

        Repo.insert!(%Target{
          job_id: job.id,
          community_id: community.id,
          plan_revision: 1,
          target_key: key,
          source_collection_keys: [key],
          collection_id: site.docs_collection_id,
          target_revision: "0"
        })

        %{
          "targetKey" => key,
          "sourceCollectionKeys" => [key],
          "existingCollectionId" => site.docs_collection_id
        }
      end

    units =
      Enum.map(targets, fn target ->
        %{"unitId" => Ecto.UUID.generate(), "targetKeys" => [target["targetKey"]]}
      end)

    plan = %{
      "targets" => targets,
      "units" => units,
      "conflicts" => [],
      "decisions" => [],
      "operations" => [
        %{"targetKey" => "desktop", "contentKey" => "guide", "contentDecision" => "create"}
      ]
    }

    payload =
      Jason.encode!(%{
        "jobId" => job.hash_id,
        "planRevision" => 1,
        "datasetDigest" => job.dataset_digest,
        "plan" => plan,
        "bindings" => []
      })

    Repo.insert!(%Plan{
      job_id: job.id,
      plan_revision: 1,
      digest: Datasets.digest(payload),
      payload: payload
    })

    input = %{command_id: Ecto.UUID.generate(), plan_revision: 1, decisions: []}
    %{job: job, actor: actor, community: community, input: input}
  end

  test "确认重放只登记一组单元，异文与旧版拒绝", ctx do
    assert {:error, :import_intent_conflict} = confirm(ctx, %{ctx.input | plan_revision: 2})
    assert {:ok, %{status: :processing} = current} = confirm(ctx, ctx.input)
    assert {:ok, ^current} = confirm(ctx, ctx.input)
    decision = %{target_key: "desktop", content_key: "guide", action: "skip"}
    assert {:error, :import_intent_conflict} = confirm(ctx, %{ctx.input | decisions: [decision]})
    assert [%Item{content_key: "guide"}] = Repo.all_by(Item, job_id: ctx.job.id)
    assert length(Repo.all_by(Attempt, job_id: ctx.job.id)) == 2
    assert length(Repo.all_by(Event, operation_ref: ctx.job.hash_id)) == 2
  end

  test "重试只重新派发失败单元，成功单元与暂存保留", ctx do
    assert {:ok, processing} = confirm(ctx, ctx.input)

    assert {:ok, principal} =
             CMS.build_import_service_principal(%{
               audience: "phoenix:import-api",
               subject: "service:import",
               token_id: Ecto.UUID.generate(),
               scopes: MapSet.new(["import:write"])
             })

    [failed, done] =
      Enum.map(processing.plan["units"], fn unit ->
        Repo.get_by!(Attempt, job_id: ctx.job.id, unit_id: unit["unitId"])
      end)

    done_key = attempt_key(ctx.job, done)
    assert {:ok, %{claimed: true} = claim} = CMS.claim_doc_import(principal, done_key)
    execution = Map.merge(done_key, Map.take(claim, [:dataset_digest, :plan_digest]))
    assert {:ok, receipt} = Import.apply(principal, execution)
    assert Repo.get!(Attempt, done.id).status == :completed

    failed_key = attempt_key(ctx.job, failed)
    assert {:ok, %{claimed: true}} = CMS.claim_doc_import(principal, failed_key)
    failure = Map.merge(failed_key, %{error_code: "upload_failed", retryable: true})

    assert {:ok, %{status: :failed, retryable: true} = failure_state} =
             CMS.fail_doc_import(principal, failure)

    command = Ecto.UUID.generate()
    delayed = Ecto.UUID.generate()

    retry = fn id, generation ->
      Jobs.retry(ctx.community, ctx.job.hash_id, ctx.actor, id, generation)
    end

    assert {:ok, current} = retry.(command, failure_state.retry_generation)
    assert {:ok, ^current} = retry.(command, failure_state.retry_generation)

    assert [%Attempt{unit_id: unit, attempt: 2} = second] =
             Repo.all_by(Attempt, command_id: command)

    assert unit == failed.unit_id

    next_key = attempt_key(ctx.job, second)
    assert {:ok, %{claimed: true}} = CMS.claim_doc_import(principal, next_key)
    next_failure = Map.merge(next_key, %{error_code: "upload_failed", retryable: true})
    assert {:ok, %{status: :failed} = next} = CMS.fail_doc_import(principal, next_failure)
    assert next.retry_generation != failure_state.retry_generation
    assert {:error, :import_intent_conflict} = retry.(delayed, failure_state.retry_generation)
    assert {:ok, ^next} = retry.(command, failure_state.retry_generation)
    assert {:error, :import_intent_conflict} = retry.(command, next.retry_generation)
    assert Repo.all_by(Attempt, command_id: delayed) == []
    assert length(Repo.all_by(Attempt, job_id: ctx.job.id)) == 3
    assert {:ok, ^receipt} = Import.apply(principal, execution)
    assert length(Repo.all_by(Item, job_id: ctx.job.id)) == 1
  end

  test "单元对账核对原实例，派发耗尽只标记对应失败", ctx do
    assert {:ok, _} = confirm(ctx, ctx.input)
    [failed, other] = Repo.all_by(Attempt, job_id: ctx.job.id)
    event = Repo.get_by!(Event, suboperation_ref: failed.instance_id)

    Repo.update!(
      Ecto.Changeset.change(event,
        dispatch_status: :failed,
        last_error_code: "import_dispatch_unavailable",
        failure_generation: event.failure_generation + 1
      )
    )

    previous = Application.get_env(:groupher_server, Dispatch)
    key = {"https://import.groupher.com/internal/import/dispatch", ["import:dispatch"]}
    cache = :groupher_service_token_cache
    tokens = :ets.lookup(cache, key)
    :ets.insert(cache, {key, "test-token", System.system_time(:second) + 600})

    Application.put_env(:groupher_server, Dispatch,
      origin: "https://import.example",
      plug: {Req.Test, __MODULE__}
    )

    on_exit(fn ->
      :ets.delete(cache, key)
      :ets.insert(cache, tokens)

      if previous do
        Application.put_env(:groupher_server, Dispatch, previous)
      else
        Application.delete_env(:groupher_server, Dispatch)
      end
    end)

    Req.Test.expect(__MODULE__, 2, fn conn ->
      assert {:ok, body, _} = Plug.Conn.read_body(conn)
      input = Jason.decode!(body)
      assert input["planRevision"] == 1 and input["phase"] == "apply"
      attempt = Enum.find([failed, other], &(&1.unit_id == input["unitId"]))
      Req.Test.json(conn, %{instanceId: attempt.instance_id, status: "unknown"})
    end)

    assert {:ok, %{status: :processing}} =
             Reconciliation.reconcile(ctx.community, ctx.job.hash_id, ctx.actor)

    assert Repo.get!(Attempt, failed.id).status == :failed
    assert Repo.get!(Attempt, other.id).status == :pending
  end

  test "镜像隐藏及社区可见性分别使旧确认和提交失效，复核后可继续", ctx do
    target = Repo.get_by!(Target, job_id: ctx.job.id, target_key: "desktop")
    site = %{ctx.community | docs_collection_id: target.collection_id}
    {_, doc, _, _} = mock_article(:doc, site, ctx.actor)
    {:ok, queue} = CMS.DocTree.Publish.Queue.read(site)

    Repo.update!(
      Ecto.Changeset.change(target, target_revision: to_string(queue.tree_lock_version))
    )

    {:ok, peer} = mock_community(ctx.actor)
    {:ok, peer} = CMS.Docs.Collections.ensure_default(peer)
    DocsPublicReadFixture.publish_peer(doc, peer)

    page =
      Repo.get_by!(DocsTreeNode,
        collection_id: peer.docs_collection_id,
        doc_id: doc.id,
        stage: :public
      )

    local =
      Repo.get_by!(DocsTreeNode,
        collection_id: target.collection_id,
        doc_id: doc.id,
        stage: :draft
      )

    mapping =
      Repo.insert!(%CollectionMapping{
        community_id: site.id,
        connection_id: ctx.job.connection_id,
        collection_id: target.collection_id,
        source_collection_key: "desktop"
      })

    Repo.insert!(%ContentMapping{
      community_id: site.id,
      connection_id: ctx.job.connection_id,
      collection_id: target.collection_id,
      content_key: "guide",
      article_id: doc.id,
      baseline: %{},
      revision: 1
    })

    Repo.insert!(%NavigationMapping{
      collection_mapping_id: mapping.id,
      node_key: "guide",
      node_type: "page",
      tree_node_id: local.node_id,
      content_key: "guide",
      navigation_digest: Datasets.digest("guide")
    })

    row = Repo.get_by!(Plan, job_id: ctx.job.id)
    snapshot = Jason.decode!(row.payload)
    targets = snapshot["plan"]["targets"]
    assert {:ok, [first]} = Bindings.read(ctx.job, site, ctx.actor, targets)
    assert is_binary(first["audienceDigest"])
    row = freeze_bindings(row, snapshot, [first])
    Repo.update!(Ecto.Changeset.change(page, hidden: true))
    assert {:error, :import_intent_conflict} = confirm(ctx, ctx.input)
    assert {:ok, [second]} = Bindings.read(ctx.job, site, ctx.actor, targets)
    refute second["audienceDigest"] == first["audienceDigest"]
    row = freeze_bindings(row, snapshot, [second])

    Repo.insert_all(
      "private_communities",
      [%{community_id: peer.id, boundary: 1, operation_ref: Ecto.UUID.bingenerate()}],
      prefix: "cms"
    )

    assert {:error, :import_intent_conflict} = confirm(ctx, ctx.input)
    assert Repo.all_by(Attempt, job_id: ctx.job.id) == []
    assert {:ok, [third]} = Bindings.read(ctx.job, site, ctx.actor, targets)
    refute third["audienceDigest"] == second["audienceDigest"]
    freeze_bindings(row, snapshot, [third])
    assert {:ok, %{status: :processing}} = confirm(ctx, ctx.input)

    assert {:ok, _} =
             Repo.transact_result(fn -> Mappings.lock_unit(ctx.job, [target], [third]) end)

    Repo.delete_all(
      from(p in "private_communities", prefix: "cms", where: p.community_id == ^peer.id)
    )

    assert {:error, :import_intent_conflict} =
             Repo.transact_result(fn -> Mappings.lock_unit(ctx.job, [target], [third]) end)
  end

  test "真实提交后 Pin、未列出页面及 Link 锚点与来源摘要一致", ctx do
    site = import_site(ctx)

    destination = %{
      "sourceCollectionKey" => "manual",
      "nodeKey" => "intro",
      "contentKey" => "intro"
    }

    link = %{
      "type" => "link",
      "nodeKey" => "start",
      "title" => "Start",
      "target" => destination,
      "anchor" => "guide%20title"
    }

    pages = ["collections", Access.at(0), "tabs", Access.at(0), "groups", Access.at(0), "pages"]

    dataset =
      FlowHelpers.dataset()
      |> put_in(["collections", Access.at(0), "pins"], [%{"nodeKey" => "intro"}])
      |> update_in(pages, fn [page] -> [Map.put(page, "unlisted", true), link] end)

    reviewed = FlowHelpers.review(site, ctx.actor, dataset)
    selected = FlowHelpers.select(site, ctx.actor, reviewed, [FlowHelpers.target(site)])
    input = %{ctx.input | plan_revision: selected.plan_revision}
    assert {:ok, current} = Confirmation.confirm(site, selected.job_id, ctx.actor, input)
    job = Repo.get_by!(Job, hash_id: current.job_id)
    attempt = Repo.get_by!(Attempt, job_id: job.id, phase: "apply")
    key = attempt_key(job, attempt)
    principal = FlowHelpers.principal()
    assert {:ok, claim} = CMS.claim_doc_import(principal, key)
    execution = Map.merge(key, Map.take(claim, [:dataset_digest, :plan_digest]))
    stage_one(principal, execution, "intro")
    assert {:ok, _} = Import.apply(principal, execution)

    page =
      Repo.get_by!(DocsTreeNode,
        collection_id: site.docs_collection_id,
        type: :page,
        stage: :draft
      )

    assert page.unlisted and not page.hidden
    assert {:ok, {plan, _}} = CMS.Import.Plans.frozen(job)
    assert {:ok, bindings} = Bindings.read(job, site, ctx.actor, plan["targets"])

    for key <- ~w(intro start) do
      binding = Enum.find(bindings, &(&1["nodeKey"] == key))
      assert binding["local"]["navigationDigest"] == binding["base"]["navigationDigest"]
    end

    node =
      Repo.get_by!(DocsTreeNode,
        collection_id: site.docs_collection_id,
        type: :link,
        stage: :draft
      )

    Repo.update!(
      Ecto.Changeset.change(node, href: String.replace(node.href, "#guide%20title", "#new"))
    )

    assert {:ok, changed} = Bindings.read(job, site, ctx.actor, plan["targets"])
    updated = Enum.find(changed, &(&1["nodeKey"] == "start"))
    refute updated["local"]["navigationDigest"] == updated["base"]["navigationDigest"]
  end

  test "换版保留 SDK 回执和历史，移除 Cloud 后拒绝悬空引用及旧尝试", ctx do
    site = import_site(ctx)
    {:ok, cloud} = CMS.Docs.Collections.create(site, %{slug: "peer", title: "Cloud"})
    {:ok, sdk} = CMS.Docs.Collections.create(site, %{slug: "sdk", title: "SDK"})
    dataset = FlowHelpers.dataset(~w(desktop cloud sdk))

    collections =
      for name <- ~w(desktop cloud sdk) do
        [source] = FlowHelpers.dataset([name])["collections"]
        %{source | "sourceCollectionKey" => name, "slug" => name, "title" => name}
      end

    link = %{"sourceCollectionKey" => "cloud", "nodeKey" => "cloud", "contentKey" => "cloud"}

    dataset =
      %{dataset | "collections" => collections}
      |> put_in(["contents", Access.at(0), "links"], [link])

    targets =
      for {name, target} <- [{"desktop", site}, {"cloud", cloud}, {"sdk", sdk}] do
        %{FlowHelpers.target(target, name) | source_collection_keys: [name]}
      end

    reviewed = FlowHelpers.review(site, ctx.actor, dataset)
    selected = FlowHelpers.select(site, ctx.actor, reviewed, targets)

    assert {:ok, current} =
             Confirmation.confirm(site, selected.job_id, ctx.actor, %{
               ctx.input
               | plan_revision: selected.plan_revision
             })

    assert [shared, independent] = current.plan["units"]
    assert shared["targetKeys"] == ~w(cloud desktop)
    assert independent["targetKeys"] == ["sdk"]

    job = Repo.get_by!(Job, hash_id: current.job_id)
    principal = FlowHelpers.principal()

    [old, sdk_key] =
      for unit <- [shared, independent] do
        attempt = Repo.get_by!(Attempt, job_id: job.id, unit_id: unit["unitId"])
        key = attempt_key(job, attempt)
        assert {:ok, claim} = CMS.claim_doc_import(principal, key)
        Map.merge(key, Map.take(claim, [:dataset_digest, :plan_digest]))
      end

    stage_one(principal, sdk_key, "sdk")
    assert {:ok, receipt} = Import.apply(principal, sdk_key)
    [id] = Map.keys(receipt["articles"])
    events = Repo.all_by(CMS.Model.ArticleEvent, article_id: id)
    assert [_] = events

    failure =
      old
      |> Map.drop([:dataset_digest, :plan_digest])
      |> Map.merge(%{error_code: "network", retryable: true})

    assert {:ok, failed} = CMS.fail_doc_import(principal, failure)

    next = FlowHelpers.select(site, ctx.actor, failed, [hd(targets)])
    assert next.plan_revision == current.plan_revision + 1
    assert [%{"targetKeys" => ["desktop"]}] = next.plan["units"]
    assert next.unit_receipts[independent["unitId"]] == receipt
    assert Enum.any?(next.plan["conflicts"], &(&1["code"] == "unresolvedReference"))

    assert {:error, :import_job_not_ready} =
             Confirmation.confirm(site, next.job_id, ctx.actor, %{
               ctx.input
               | command_id: Ecto.UUID.generate(),
                 plan_revision: next.plan_revision
             })

    assert {:error, :import_attempt_stale} = Import.apply(principal, old)
    assert {:error, :import_attempt_stale} = CMS.fail_doc_import(principal, failure)
    assert Repo.all_by(CMS.Model.ArticleEvent, article_id: id) == events
    assert length(Repo.all_by(Attempt, job_id: job.id, phase: "apply")) == 2

    skip = [%{target_key: "desktop", content_key: "desktop", action: "skip"}]
    revised = FlowHelpers.select(site, ctx.actor, next, [hd(targets)], skip)
    assert revised.plan["conflicts"] == []

    command = %{
      command_id: Ecto.UUID.generate(),
      plan_revision: revised.plan_revision,
      decisions: skip
    }

    assert {:ok, %{status: :processing} = resumed} =
             Confirmation.confirm(site, revised.job_id, ctx.actor, command)

    assert resumed.unit_receipts[independent["unitId"]] == receipt
    assert {:ok, ^resumed} = Confirmation.confirm(site, revised.job_id, ctx.actor, command)

    assert {:error, :import_intent_conflict} =
             Confirmation.confirm(site, revised.job_id, ctx.actor, ctx.input)

    assert [%Attempt{plan_revision: revision}] =
             Repo.all_by(Attempt, command_id: command.command_id)

    assert revision == revised.plan_revision
    assert Repo.all_by(CMS.Model.ArticleEvent, article_id: id) == events
  end

  test "目标版本变化拒绝确认，预览事件不接受执行字段", ctx do
    [target | _] = Repo.all_by(Target, job_id: ctx.job.id)
    Repo.update!(Ecto.Changeset.change(target, target_revision: "9"))
    assert {:error, :import_intent_conflict} = confirm(ctx, ctx.input)
    assert Repo.all_by(Attempt, job_id: ctx.job.id) == []
    key = %{job_id: ctx.job.hash_id, plan_revision: 1}
    assert Dispatch.valid_preview?(key)
    refute Dispatch.valid_preview?(Map.put(key, :attempt, 1))
    refute Dispatch.valid_payload?(key)
  end

  defp import_site(ctx) do
    FlowHelpers.secret()
    permissions = %{"doc.import" => true, "doc.queue.write" => true}

    simu_conn(:user, ctx.actor,
      passport: %{
        global: %{is_root: false, permissions: %{}},
        communities: %{ctx.community.slug => %{permissions: permissions}},
        community_permissions: %{}
      }
    )

    %{
      ctx.community
      | docs_collection_id:
          Repo.get_by!(Target,
            job_id: ctx.job.id,
            target_key: "desktop"
          ).collection_id
    }
  end

  defp stage_one(principal, execution, content) do
    raw = Jason.encode!([%{"type" => "p", "children" => [%{"text" => content}]}])
    body = mock_body_bag(raw) |> Jason.encode!() |> Jason.decode!()
    items = [%{content_key: content, source_digest: Datasets.digest(content), body_bag: body}]

    assert {:ok, _} =
             Staging.stage(
               principal,
               Map.merge(
                 execution,
                 %{items: items, request_bytes: byte_size(Jason.encode!(items))}
               )
             )
  end

  defp attempt_key(job, attempt) do
    attempt
    |> Map.take([:phase, :attempt, :plan_revision, :unit_id, :instance_id])
    |> Map.put(:job_id, job.hash_id)
  end

  defp freeze_bindings(row, snapshot, bindings) do
    payload = Jason.encode!(%{snapshot | "bindings" => bindings})
    Repo.update!(Ecto.Changeset.change(row, payload: payload, digest: Datasets.digest(payload)))
  end

  defp confirm(ctx, input) do
    Confirmation.confirm(ctx.community, ctx.job.hash_id, ctx.actor, input)
  end
end
