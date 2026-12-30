defmodule GroupherServer.CMS.ImportEntryTest do
  @moduledoc "社区导入命令、集合目标和 Worker 身份边界。"

  use GroupherServer.TestMate, async: false

  import GroupherServer.CMS.Import.FlowHelpers

  alias CMS.Import.Model.Job
  alias CMS.Import.Model.Job.{Attempt, Target}
  alias CMS.Import.ServicePrincipal
  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.EventHub
  alias EventHub.Model.Event

  setup context do
    if context[:committed_fixture], do: :ok, else: fixture()
  end

  defp fixture do
    secret()
    {:ok, actor} = db_insert(:user)
    {:ok, community} = db_insert(:community)
    grant_import(actor, community)
    {:ok, actor: actor, community: community}
  end

  test "根入口在创建任务前拒绝非法命令、来源和回调形状", ctx do
    input = start_input()
    job = %{job_id: Ecto.UUID.generate()}
    invalid = {:error, :import_input_invalid}
    assert ^invalid = CMS.start_doc_import(nil, nil, nil)
    assert ^invalid = CMS.start_doc_import(ctx.community, nil, input)
    assert ^invalid = CMS.start_doc_import(ctx.community, ctx.actor, %{input | command_id: "bad"})
    assert ^invalid = CMS.start_doc_import(ctx.community, ctx.actor, Map.put(input, :actor_id, 1))

    for source <- [
          %{input.source | repo: "../docs"},
          %{input.source | content_root: "docs/../secret"},
          %{input.source | branch: ""},
          Map.put(input.source, :token, "extra")
        ] do
      assert ^invalid = CMS.start_doc_import(ctx.community, ctx.actor, %{input | source: source})
    end

    assert ^invalid = CMS.claim_doc_import(principal(), %{key(job) | instance_id: "other"})
    assert ^invalid = CMS.complete_doc_import(principal(), key(job))
    assert ^invalid = CMS.fail_doc_import(principal(), key(job))
    assert ^invalid = CMS.doc_import_plan(principal(), %{job_id: job.job_id, plan_revision: 0})
    assert Repo.all_by(Job, community_id: ctx.community.id) == []
  end

  test "不存在的社区不能创建任务", ctx do
    missing = %{ctx.community | id: ctx.community.id + 1_000_000}
    assert {:error, :import_forbidden} = CMS.start_doc_import(missing, ctx.actor, start_input())
    assert Repo.all_by(Job, community_id: ctx.community.id) == []
  end

  test "非法任务引用与越权读取分别拒绝，跨社区和其他操作者均不可见", ctx do
    job = start(ctx.community, ctx.actor)
    {:ok, other} = db_insert(:community)
    {:ok, peer} = db_insert(:user)
    grant_import(ctx.actor, other)
    grant_import(peer, ctx.community)
    grant_import(ctx.actor, ctx.community)

    for operation <- [
          &CMS.doc_import_job(&1, &2, &3),
          &CMS.cancel_doc_import(&1, &2, &3),
          &CMS.retry_doc_import(&1, &2, &3, Ecto.UUID.generate(), String.duplicate("0", 64))
        ] do
      assert {:error, :import_input_invalid} = operation.(ctx.community, "bad", ctx.actor)
      assert {:error, :import_job_not_found} = operation.(other, job.job_id, ctx.actor)
      assert {:error, :import_job_not_found} = operation.(ctx.community, job.job_id, peer)
    end

    assert {:ok, ^job} = CMS.doc_import_job(ctx.community, job.job_id, ctx.actor)
    assert {:error, :import_input_invalid} = CMS.doc_import_job(ctx.community, job.job_id, nil)
  end

  test "同社区独立副本与显式目标绑定，改默认集合后仍按冻结计划定位", ctx do
    {:ok, desktop} = CMS.Docs.Collections.ensure_default(ctx.community)
    {:ok, cloud} = CMS.Docs.Collections.create(ctx.community, %{slug: "cloud", title: "Cloud"})
    job = review(ctx.community, ctx.actor)
    targets = [target(desktop), target(cloud, "cloud")]
    selected = select(ctx.community, ctx.actor, job, targets)
    assert {:ok, _} = CMS.Docs.Collections.set_default(ctx.community, cloud.docs_collection_id)
    assert {:ok, ^selected} = CMS.doc_import_job(ctx.community, job.job_id, ctx.actor)
    assert [%{"targetKeys" => ["cloud"]}, %{"targetKeys" => ["desktop"]}] = selected.plan["units"]
    pages = Enum.filter(selected.plan["operations"], &(&1["nodeType"] == "page"))
    assert [one, two] = pages
    refute one["contentIdentity"] == two["contentIdentity"]
    assert one["contentKey"] == two["contentKey"]
    worker = frozen(selected)
    assert worker.plan == selected.plan
    assert CMS.Import.Datasets.digest(worker.payload) == worker.plan_digest
    assert %{"plan" => full, "jobId" => id, "planRevision" => 1} = Jason.decode!(worker.payload)
    assert id == selected.job_id
    private_fields = ~w(retained plannedNodeId plannedArticleId)
    assert Enum.all?(full["operations"], &is_binary(&1["plannedNodeId"]))
    planned = for %{"nodeType" => "page"} = op <- full["operations"], do: op["plannedArticleId"]
    assert [first, second] = planned
    assert first != second
    assert {:ok, ^first} = Ecto.UUID.cast(first)
    assert {:ok, ^second} = Ecto.UUID.cast(second)

    for op <- selected.plan["operations"], field <- private_fields do
      refute Map.has_key?(op, field)
    end

    projected =
      Map.update!(full, "operations", fn rows ->
        Enum.map(rows, &Map.drop(&1, private_fields))
      end)

    assert selected.plan == projected

    stale = selection(job, [target(cloud)])

    assert {:error, :import_intent_conflict} =
             CMS.select_doc_import_targets(ctx.community, job.job_id, ctx.actor, stale)

    {:ok, foreign} = db_insert(:community)
    {:ok, foreign} = CMS.Docs.Collections.ensure_default(foreign)
    outside = selection(selected, [target(foreign)])

    assert {:error, :import_job_not_found} =
             CMS.select_doc_import_targets(ctx.community, job.job_id, ctx.actor, outside)

    row = Repo.get_by!(Job, hash_id: job.job_id)
    assert row.plan_revision == 1
    assert length(Repo.all_by(Target, job_id: row.id)) == 2
    assert Repo.all_by(CMS.Model.DocsTreeNode, community_id: ctx.community.id) == []
  end

  @tag :committed_fixture
  test "concurrent starts reuse the same job, attempt and dispatch event" do
    Sandbox.unboxed_run(Repo, fn ->
      {:ok, actor} = db_insert(:user)
      community = committed_community(actor)
      grant_import(actor, community)

      try do
        input = start_input()
        parent = self()

        tasks =
          for _ <- 1..2 do
            Task.async(fn ->
              Sandbox.unboxed_run(Repo, fn ->
                [[pid]] = Repo.query!("SELECT pg_backend_pid()").rows
                send(parent, {:ready, pid})
                assert_receive :start, 5_000
                CMS.start_doc_import(community, actor, input)
              end)
            end)
          end

        assert_receive {:ready, first}, 5_000
        assert_receive {:ready, second}, 5_000
        assert first != second
        Enum.each(tasks, &send(&1.pid, :start))

        assert [{:ok, first_job}, {:ok, second_job}] = Task.await_many(tasks, 10_000)
        assert first_job.job_id == second_job.job_id

        assert [stored] =
                 Repo.all_by(Job, community_id: community.id, command_id: input.command_id)

        assert [%Attempt{attempt: 1}] = Repo.all_by(Attempt, job_id: stored.id)

        assert [%Event{type: "doc_import_requested"}] =
                 Repo.all_by(Event, operation_ref: stored.hash_id)
      after
        assert {:ok, :ok} = CMS.Seeds.FullCommunity.delete(community.slug)
      end
    end)
  end

  test "用户和服务入口分别拒绝错误身份，服务凭据必须完整", ctx do
    job = start(ctx.community, ctx.actor)

    assert {:error, :import_input_invalid} =
             CMS.cancel_doc_import(ctx.community, job.job_id, principal())

    assert {:error, %{reason: :import_service_principal_invalid}} =
             CMS.build_import_service_principal(%{})

    assert {:error, %{reason: :import_service_principal_invalid}} =
             CMS.build_import_service_principal(%{claims() | scopes: ["import:write"]})

    assert {:ok, %ServicePrincipal{} = audience} =
             CMS.build_import_service_principal(%{claims() | audience: "other-api"})

    assert {:ok, %ServicePrincipal{} = scope} =
             CMS.build_import_service_principal(%{claims() | scopes: MapSet.new(["read"])})

    for invalid <- [ctx.actor, claims(), %{}, audience, scope] do
      assert {:error, %{reason: :import_service_principal_invalid}} =
               CMS.claim_doc_import(invalid, key(job))

      assert {:error, %{reason: :import_service_principal_invalid}} =
               CMS.fail_doc_import(invalid, key(job))

      assert {:error, %{reason: :import_service_principal_invalid}} =
               CMS.complete_doc_import(invalid, key(job))

      assert {:error, %{reason: :import_service_principal_invalid}} =
               CMS.doc_import_plan(invalid, %{job_id: job.job_id, plan_revision: 1})
    end

    assert {:ok, %{claimed: true} = claim} = CMS.claim_doc_import(principal(), key(job))
    assert {:ok, ^claim} = CMS.claim_doc_import(principal(), key(job))
  end

  test "签名回调重放、失败重试及取消均按当前尝试隔离", ctx do
    job = start(ctx.community, ctx.actor)
    first = claim(job)
    failure = Map.merge(first, %{error_code: "network", retryable: true})

    assert {:ok, %{status: :failed, retryable: true} = failed} =
             CMS.fail_doc_import(principal(), failure)

    assert {:ok, ^failed} = CMS.fail_doc_import(principal(), failure)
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
    receipt = receipt(key(job, 2), dataset())

    assert {:ok, %{status: :reviewing} = reviewing} =
             CMS.complete_doc_import(principal(), receipt)

    assert {:ok, ^reviewing} = CMS.complete_doc_import(principal(), receipt)

    assert {:ok, %{status: :cancelled} = cancelled} =
             CMS.cancel_doc_import(ctx.community, job.job_id, ctx.actor)

    assert {:ok, ^cancelled} = CMS.cancel_doc_import(ctx.community, job.job_id, ctx.actor)
    assert {:error, :import_attempt_stale} = CMS.complete_doc_import(principal(), receipt)
    row = Repo.get_by!(Job, hash_id: job.job_id)
    assert length(Repo.all_by(Attempt, job_id: row.id)) == 2
  end

  defp grant_import(actor, community) do
    permissions = %{"doc.import" => true}

    _conn =
      simu_conn(:user, actor,
        passport: %{
          global: %{is_root: false, permissions: %{}},
          communities: %{community.slug => %{permissions: permissions}},
          community_permissions: %{}
        }
      )
  end
end
