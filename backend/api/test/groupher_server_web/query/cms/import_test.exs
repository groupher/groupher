defmodule GroupherServer.TestWeb.Query.CMS.ImportTest do
  @moduledoc "验证社区任务的登录入口和 Worker 回调的服务边界。"

  use GroupherServer.TestMate, async: false

  import Plug.Conn
  import ExUnit.CaptureLog
  alias GroupherServerWeb.{Schema, ServiceAuth.Verifier}

  @fields "jobId status planRevision expiresAt progress targets errorCode retryable retryGeneration actions sourceCollections plan"
  @difference """
  query DocImportDifference(
    $community: String!, $jobId: ID!, $planRevision: Int!, $targetKey: String!,
    $sourceCollectionKey: String!, $nodeKey: String!, $contentKey: String
  ) {
    docImportDifference(
      community: $community, jobId: $jobId, planRevision: $planRevision, targetKey: $targetKey,
      sourceCollectionKey: $sourceCollectionKey, nodeKey: $nodeKey, contentKey: $contentKey
    ) {
      articleTitle { base { status value } source { status value } local { status value } }
      body { base { status value } source { status truncated value } local { status value } }
      navigation { source { status value } }
      assets { source { status value } }
    }
  }
  """
  @sources """
  query DocImportSources($community: String!) {
    docImportSources(community: $community) {
      connectionId platform repo branch contentRoot sourceKey status version actions
      mappings { sourceCollectionKey collectionId collectionSlug sourceRevision syncedAt }
    }
  }
  """
  @check_source """
  mutation CheckDocImportSource($community: String!, $connectionId: ID!, $version: String!, $commandId: ID!) {
    checkDocImportSource(
      community: $community, connectionId: $connectionId, version: $version, commandId: $commandId
    ) { jobId }
  }
  """
  @disconnect_source """
  mutation DisconnectDocImportSource($community: String!, $connectionId: ID!, $version: String!, $commandId: ID!) {
    disconnectDocImportSource(
      community: $community, connectionId: $connectionId, version: $version, commandId: $commandId
    ) { connectionId status version actions }
  }
  """
  @start """
  mutation StartDocImport($community: String!, $commandId: ID!, $source: ImportSourceInput!) {
    startDocImport(community: $community, commandId: $commandId, source: $source) { #{@fields} }
  }
  """
  @job """
  query ImportJob($community: String!, $jobId: ID!) {
    importJob(community: $community, jobId: $jobId) { #{@fields} }
  }
  """
  @cancel """
  mutation CancelDocImport($community: String!, $jobId: ID!) {
    cancelDocImport(community: $community, jobId: $jobId) { #{@fields} }
  }
  """
  @select """
  mutation SelectDocImportTargets(
    $community: String!, $jobId: ID!, $planRevision: Int!, $targets: [ImportTargetInput!]!,
    $decisions: [ImportDecisionInput!]!
  ) {
    selectDocImportTargets(
      community: $community, jobId: $jobId, planRevision: $planRevision,
      targets: $targets, decisions: $decisions
    ) { #{@fields} }
  }
  """
  @confirm """
  mutation ConfirmDocImport(
    $community: String!, $jobId: ID!, $planRevision: Int!, $commandId: ID!,
    $decisions: [ImportDecisionInput!]!
  ) {
    confirmDocImport(
      community: $community, jobId: $jobId, planRevision: $planRevision,
      commandId: $commandId, decisions: $decisions
    ) { #{@fields} }
  }
  """
  @retry """
  mutation RetryDocImport($community: String!, $jobId: ID!, $commandId: ID!, $retryGeneration: String!) {
    retryDocImport(
      community: $community, jobId: $jobId, commandId: $commandId, retryGeneration: $retryGeneration
    ) { #{@fields} }
  }
  """

  setup do
    {:ok, actor} = db_insert(:user)
    {:ok, community} = db_insert(:community)
    conn = import_user(actor, community)
    source = %{platform: "github", repo: "acme/docs", branch: "main", contentRoot: "docs"}
    input = %{community: community.slug, source: source, commandId: Ecto.UUID.generate()}
    {:ok, conn: conn, community: community, actor: actor, input: input}
  end

  test "只公开社区任务入口，移除客户端提交预览树和服务回调的旧字段" do
    queries = Absinthe.Schema.lookup_type(Schema, :query).fields
    mutations = Absinthe.Schema.lookup_type(Schema, :mutation).fields

    assert Map.keys(queries.import_job.args) |> Enum.sort() == [:community, :job_id]

    assert Map.keys(mutations.start_doc_import.args) |> Enum.sort() ==
             [:command_id, :community, :source]

    assert Map.keys(mutations.select_doc_import_targets.args) |> Enum.sort() ==
             [:community, :decisions, :job_id, :plan_revision, :targets]

    assert Enum.sort(Map.keys(mutations.confirm_doc_import.args)) ==
             [:command_id, :community, :decisions, :job_id, :plan_revision]

    refute Map.has_key?(queries, :preview_doc_import_target)
    refute Map.has_key?(queries, :can_import_docs)

    for field <- [:stage_doc_import_bodies, :apply_doc_import, :fail_doc_import] do
      refute Map.has_key?(mutations, field)
    end
  end

  test "差异查询拒绝匿名、其他操作者及尚未生成计划的任务", ctx do
    job = start(ctx)

    input = %{
      community: ctx.community.slug,
      jobId: job["jobId"],
      planRevision: 1,
      targetKey: "docs",
      sourceCollectionKey: "docs",
      nodeKey: "intro",
      contentKey: "intro"
    }

    {:ok, other} = db_insert(:user)

    for conn <- [build_conn(), import_user(other, ctx.community), ctx.conn] do
      assert %{"errors" => [_ | _]} = graphql(conn, @difference, input)
    end
  end

  test "来源列表和管理操作拒绝匿名及未知连接", ctx do
    vars = %{community: ctx.community.slug}
    assert %{"errors" => [_ | _]} = graphql(build_conn(), @sources, vars)
    assert %{"data" => %{"docImportSources" => []}} = graphql(ctx.conn, @sources, vars)

    input =
      Map.merge(vars, %{
        connectionId: Ecto.UUID.generate(),
        version: "invalid",
        commandId: Ecto.UUID.generate()
      })

    for operation <- [@check_source, @disconnect_source] do
      assert %{"errors" => [_ | _]} = graphql(build_conn(), operation, input)
      assert %{"errors" => [_ | _]} = graphql(ctx.conn, operation, input)
    end
  end

  test "来源列表只返回本人连接，检查更新以版本和命令恢复同一任务", ctx do
    original = start(ctx)
    vars = %{community: ctx.community.slug}
    assert %{"data" => %{"docImportSources" => [source]}} = graphql(ctx.conn, @sources, vars)

    assert %{
             "platform" => "github",
             "repo" => "acme/docs",
             "branch" => "main",
             "contentRoot" => "docs",
             "status" => "active",
             "mappings" => [],
             "connectionId" => id,
             "version" => version
           } = source

    assert "check_updates" in source["actions"]
    assert {:ok, ^id} = Ecto.UUID.cast(id)

    input =
      Map.merge(vars, %{connectionId: id, version: version, commandId: Ecto.UUID.generate()})

    {:ok, other} = db_insert(:user)
    other_conn = import_user(other, ctx.community)
    assert %{"data" => %{"docImportSources" => []}} = graphql(other_conn, @sources, vars)
    assert %{"errors" => [_ | _]} = graphql(other_conn, @check_source, input)

    assert %{"errors" => [_ | _]} =
             graphql(ctx.conn, @check_source, %{input | version: String.duplicate("0", 64)})

    assert %{"data" => %{"checkDocImportSource" => %{"jobId" => job_id}}} =
             graphql(ctx.conn, @check_source, input)

    refute job_id == original["jobId"]

    assert %{"data" => %{"checkDocImportSource" => %{"jobId" => ^job_id}}} =
             graphql(ctx.conn, @check_source, input)

    assert %{"errors" => [_ | _]} = graphql(ctx.conn, @disconnect_source, input)
  end

  test "断开来源要求队列配置权限，取消在途任务后可重放，撤权后拒绝重放", ctx do
    job = start(ctx)
    vars = %{community: ctx.community.slug}
    assert %{"data" => %{"docImportSources" => [source]}} = graphql(ctx.conn, @sources, vars)
    refute "disconnect" in source["actions"]

    input =
      Map.merge(vars, %{
        connectionId: source["connectionId"],
        version: source["version"],
        commandId: Ecto.UUID.generate()
      })

    permissions = %{"doc.import" => true, "doc.queue.configure" => true}
    manager = import_user(ctx.actor, ctx.community, permissions)
    assert %{"data" => %{"docImportSources" => [managed]}} = graphql(manager, @sources, vars)
    assert "disconnect" in managed["actions"]
    assert %{"errors" => [_ | _]} = graphql(manager, @disconnect_source, input)

    assert %{"data" => %{"cancelDocImport" => %{"status" => "cancelled"}}} =
             graphql(manager, @cancel, Map.put(vars, :jobId, job["jobId"]))

    assert %{"data" => %{"disconnectDocImportSource" => disabled}} =
             graphql(manager, @disconnect_source, input)

    assert %{"status" => "disabled", "actions" => [], "version" => version} = disabled
    assert disabled["connectionId"] == input.connectionId
    refute version == input.version

    assert %{"data" => %{"disconnectDocImportSource" => ^disabled}} =
             graphql(manager, @disconnect_source, input)

    assert %{"data" => %{"docImportSources" => [stored]}} = graphql(manager, @sources, vars)
    assert Map.take(stored, Map.keys(disabled)) == disabled

    assert %{"errors" => [_ | _]} =
             graphql(manager, @disconnect_source, %{input | commandId: Ecto.UUID.generate()})

    revoked =
      import_user(ctx.actor, ctx.community, %{permissions | "doc.queue.configure" => false})

    assert %{"errors" => [_ | _]} = graphql(revoked, @disconnect_source, input)
  end

  test "同一命令恢复任务，其他用户无法读取，只有发起人可取消", ctx do
    assert %{"errors" => [_ | _]} = graphql(build_conn(), @start, ctx.input)

    assert %{"errors" => [_ | _]} =
             graphql(ctx.conn, @start, Map.put(ctx.input, :commandId, "bad"))

    job = start(ctx)
    assert job["status"] == "analyzing"
    assert job["planRevision"] == 0
    assert job["targets"] == []
    assert job["sourceCollections"] == []
    assert job["plan"] == nil
    assert "cancel" in job["actions"]
    assert start(ctx)["jobId"] == job["jobId"]
    vars = %{community: ctx.community.slug, jobId: job["jobId"]}
    assert %{"data" => %{"importJob" => ^job}} = graphql(ctx.conn, @job, vars)

    {:ok, other} = db_insert(:user)
    assert %{"errors" => [_ | _]} = graphql(import_user(other, ctx.community), @job, vars)

    targets = [
      %{
        targetKey: "docs",
        sourceCollectionKeys: ["docs"],
        existingCollectionId: Ecto.UUID.generate()
      }
    ]

    selection = Map.merge(vars, %{planRevision: 0, decisions: [], targets: targets})
    assert %{"errors" => [_ | _]} = graphql(ctx.conn, @select, selection)

    assert %{"data" => %{"cancelDocImport" => %{"status" => "cancelled"}}} =
             graphql(ctx.conn, @cancel, vars)
  end

  test "引用冲突保留来源稳定键，不透传目标内部身份" do
    alias GroupherServerWeb.ImportContract

    reference = %{"sourceCollectionKey" => "other", "nodeKey" => "target", "contentKey" => "body"}

    issue = %{
      "code" => "unresolvedReference",
      "nodeKey" => "origin",
      "reference" => Map.merge(reference, %{"articleId" => "private", "treeNodeId" => "private"})
    }

    job = %{
      job_id: Ecto.UUID.generate(),
      status: :ready,
      plan_revision: 1,
      expires_at: DateTime.utc_now(),
      progress: %{},
      source_collections: [],
      plan: %{"conflicts" => [issue]},
      targets: [],
      error_code: nil,
      retryable: false,
      retry_generation: nil,
      actions: []
    }

    assert %{"conflicts" => [%{"nodeKey" => "origin", "reference" => ^reference}]} =
             ImportContract.projection(job).plan
  end

  test "apply 领取保留动态正文键和图片键的精确拼写" do
    refs = %{
      "intro_v2" => %{
        "sourceCollectionKey" => "docs_v2",
        "links" => [],
        "assets" => %{"image_1" => "asset_example"}
      }
    }

    unit = %{
      claimed: true,
      expires_at: DateTime.utc_now(),
      plan_digest: "plan",
      dataset_digest: "dataset",
      dataset_ref: "ref",
      references: refs
    }

    assert %{references: ^refs} = GroupherServerWeb.ImportContract.callback(unit)
  end

  test "领域错误保留内部诊断，提交冲突不会被标成可重试的服务故障" do
    alias GroupherServerWeb.ImportContract

    for reason <- [
          :invalid_import_unit,
          :duplicate_tree_identity,
          :invalid_tree_parent,
          :invalid_public_node,
          :docs_tree_changed,
          :invalid_doc_identity,
          :invalid_doc_lifecycle,
          :doc_image_unavailable,
          :binding_scope_mismatch,
          :revision_conflict,
          :scope_occupied,
          :invalid_content,
          :history_identity_mismatch
        ] do
      wrapped = %{reason: {reason, "private-marker"}}
      assert ImportContract.domain_code(wrapped) == reason
      assert ImportContract.error(wrapped) == {409, "import_intent_conflict", false}
    end

    version = {:queue_version_conflict, :tree_lock_version, 18}
    assert ImportContract.domain_code(version) == :queue_version_conflict
    assert ImportContract.error(version) == {409, "import_intent_conflict", false}

    assert ImportContract.error(%Ecto.Changeset{valid?: false}) ==
             {409, "import_intent_conflict", false}

    for reason <- [:transaction_required, :queue_initialization_failed, :event_hub_disabled] do
      assert ImportContract.domain_code(reason) == reason
      assert ImportContract.error(reason) == {503, "import_dispatch_unavailable", true}
    end

    assert ImportContract.domain_code({:unknown, "private-marker"}) ==
             :import_dispatch_unavailable
  end

  describe "Worker 回调" do
    setup do
      key = JOSE.JWK.generate_key({:rsa, 2048})
      kid = Ecto.UUID.generate()
      {_, public_key} = key |> JOSE.JWK.to_public() |> JOSE.JWK.to_map()
      previous = Application.get_env(:groupher_server, Verifier)

      Application.put_env(:groupher_server, Verifier,
        issuer: "https://auth.test",
        audiences: ["phoenix:import-api", "phoenix:view-api"],
        jwks: %{"keys" => [Map.put(public_key, "kid", kid)]}
      )

      on_exit(fn -> Application.put_env(:groupher_server, Verifier, previous) end)
      secret = Ecto.UUID.generate()
      previous_secret = System.get_env("IMPORT_COMPLETION_SECRET")
      System.put_env("IMPORT_COMPLETION_SECRET", secret)

      on_exit(fn ->
        if previous_secret do
          System.put_env("IMPORT_COMPLETION_SECRET", previous_secret)
        else
          System.delete_env("IMPORT_COMPLETION_SECRET")
        end
      end)

      {:ok, signer: {key, kid}, secret: secret}
    end

    test "只接受指定服务凭据和完整的尝试身份", ctx do
      body = identity(start(ctx)["jobId"], 1)

      assert %{"errorCode" => "import_service_principal_invalid"} =
               callback(ctx.conn, "claim", body, 401)

      for overrides <- [
            %{"aud" => "phoenix:view-api"},
            %{"scope" => "view:track"},
            %{"sub" => "service:other"}
          ] do
        assert %{"errorCode" => "import_service_principal_invalid"} =
                 callback(service(ctx, overrides), "claim", body, 401)
      end

      for invalid <- [Map.delete(body, :instanceId), Map.put(body, :actorId, 1)] do
        assert %{"errorCode" => "import_input_invalid", "retryable" => false} =
                 callback(service(ctx), "claim", invalid, 400)
      end
    end

    test "图片上传只接受当前执行单元，拒绝冒用操作者及其他服务", ctx do
      id = Ecto.UUID.generate()
      unit = Ecto.UUID.generate()
      digest = String.duplicate("a", 64)

      input = %{
        jobId: id,
        phase: "apply",
        attempt: 1,
        planRevision: 1,
        unitId: unit,
        instanceId: "import-#{id}-apply-1-1-#{unit}",
        datasetDigest: digest,
        planDigest: digest,
        targetKey: "docs",
        contentKey: "intro",
        assetKey: "logo"
      }

      assert %{"errorCode" => "import_service_principal_invalid"} =
               upload_image(service(ctx, %{"sub" => "service:other"}), input, 401)

      for invalid <- [
            Map.put(input, :actorId, ctx.actor.id),
            Map.delete(input, :unitId),
            %{input | phase: "analyze"},
            %{input | instanceId: "other"}
          ] do
        assert %{"errorCode" => "import_input_invalid"} = upload_image(service(ctx), invalid, 400)
      end

      assert %{"errorCode" => "import_job_not_found"} = upload_image(service(ctx), input, 404)
    end

    test "上传授权从委托会话解析用户，拒绝伪造身份和无权限用户", ctx do
      input = %{communityRef: ctx.community.ref, sourceKey: "manual"}

      assert %{"errorCode" => "import_service_principal_invalid"} =
               callback(service(ctx), "archive/authorize", input, 401)

      {:ok, session} = GroupherServer.Accounts.Profiles.BrowserSessions.create(ctx.actor)

      conn =
        put_req_header(
          service(ctx),
          "x-groupher-user-authorization",
          "Bearer #{session.access_token}"
        )

      assert %{"actorId" => actor_id, "communityId" => community_id, "sourceKey" => "manual"} =
               callback(conn, "archive/authorize", input, 200)

      assert actor_id == ctx.actor.id
      assert community_id == ctx.community.id

      for invalid <- [
            Map.put(input, :actorId, 1),
            %{communityId: ctx.community.id, sourceKey: "manual"},
            %{input | communityRef: Integer.to_string(ctx.community.id)},
            %{input | communityRef: ctx.community.slug}
          ] do
        assert %{"errorCode" => "import_input_invalid"} =
                 callback(conn, "archive/authorize", invalid, 400)
      end

      unknown = %{input | communityRef: "cm_" <> String.duplicate("0", 32)}

      assert %{"errorCode" => "import_forbidden"} =
               callback(conn, "archive/authorize", unknown, 403)

      {:ok, outsider} = db_insert(:user)
      {:ok, other_session} = GroupherServer.Accounts.Profiles.BrowserSessions.create(outsider)

      outsider_conn =
        put_req_header(
          service(ctx),
          "x-groupher-user-authorization",
          "Bearer #{other_session.access_token}"
        )

      assert %{"errorCode" => "import_forbidden"} =
               callback(outsider_conn, "archive/authorize", input, 403)
    end

    test "归档登记只接受受信服务和签名原文", ctx do
      ref = "import/uploads/#{Ecto.UUID.generate()}.zip"
      digest = String.duplicate("a", 64)
      expires = DateTime.utc_now(:second) |> DateTime.add(600) |> DateTime.to_iso8601()
      fields = ["archive", ctx.community.id, ctx.actor.id, "manual", ref, digest, expires]
      proof = sign(ctx, fields)

      input = %{
        communityId: ctx.community.id,
        actorId: ctx.actor.id,
        artifactRef: ref,
        sourceKey: "manual",
        digest: digest,
        expiresAt: expires,
        proof: proof
      }

      assert %{"errorCode" => "import_service_principal_invalid"} =
               callback(service(ctx, %{"sub" => "service:other"}), "archive", input, 401)

      assert %{"errorCode" => "import_proof_invalid"} =
               callback(
                 service(ctx),
                 "archive",
                 %{input | digest: String.duplicate("b", 64)},
                 409
               )

      assert %{"artifactRef" => ^ref, "sourceKey" => "manual", "expiresAt" => ^expires} =
               callback(service(ctx), "archive", input, 200)

      source = %{platform: "archive", sourceKey: "manual", artifactRef: ref}
      job = start(%{ctx | input: %{ctx.input | source: source}})

      assert %{"source" => %{"digest" => ^digest}} =
               callback(service(ctx), "claim", identity(job["jobId"], 1), 200)
    end

    test "完成响应丢失后恢复同一结果，目标由登录用户明确选择", ctx do
      id = start(ctx)["jobId"]
      body = identity(id, 1)
      assert %{"claimed" => true} = callback(service(ctx), "claim", body, 200)
      receipt = completion(ctx, body)

      assert %{"errorCode" => "import_service_principal_invalid"} =
               callback(service(ctx, %{"sub" => "service:other"}), "complete", receipt, 401)

      assert %{"status" => "reviewing", "actions" => actions} =
               completed =
               callback(service(ctx), "complete", receipt, 200)

      assert "selectTargets" in actions
      assert [%{"sourceCollectionKey" => "docs"}] = completed["sourceCollections"]
      assert callback(service(ctx), "complete", receipt, 200) == completed
      refute Map.has_key?(completed, "datasetRef")
      refute Map.has_key?(completed, "completionProof")

      {:ok, site} = GroupherServer.CMS.Docs.Collections.ensure_default(ctx.community)

      target = %{
        targetKey: "docs",
        sourceCollectionKeys: ["docs"],
        existingCollectionId: site.docs_collection_id
      }

      decisions = [%{targetKey: "docs", contentKey: "intro", action: "independentCopy"}]

      vars = %{
        community: ctx.community.slug,
        jobId: id,
        planRevision: 0,
        targets: [target],
        decisions: decisions
      }

      assert %{"data" => %{"selectDocImportTargets" => selected}} =
               graphql(ctx.conn, @select, vars)

      assert selected["planRevision"] == 1

      assert [%{"targetKey" => "docs", "existingCollectionId" => collection}] =
               selected["targets"]

      assert collection == site.docs_collection_id
      assert selected["plan"] != nil
      assert %{"errors" => [_ | _]} = graphql(ctx.conn, @select, vars)

      assert %{
               "plan" => projected,
               "payload" => payload,
               "planDigest" => digest,
               "datasetRef" => ref
             } =
               callback(service(ctx), "plan", %{jobId: id, planRevision: 1}, 200)

      assert %{
               "jobId" => ^id,
               "planRevision" => 1,
               "datasetDigest" => dataset_digest,
               "plan" => frozen,
               "bindings" => bindings
             } = Jason.decode!(payload)

      assert dataset_digest == receipt.datasetDigest
      assert is_list(bindings)
      page = Enum.find(selected["plan"]["operations"], &(&1["nodeType"] == "page"))

      assert %{
               "body" => %{"base" => nil, "source" => digest_value, "local" => nil},
               "navigation" => %{"base" => nil, "source" => _, "local" => nil},
               "assets" => %{"base" => _, "source" => _, "local" => _}
             } = page["comparison"]

      difference = %{
        community: ctx.community.slug,
        jobId: id,
        planRevision: 1,
        targetKey: page["targetKey"],
        sourceCollectionKey: page["sourceCollectionKey"],
        nodeKey: page["nodeKey"],
        contentKey: page["contentKey"]
      }

      for invalid <- [
            %{difference | planRevision: 2},
            %{difference | nodeKey: "missing"},
            %{difference | contentKey: nil},
            %{difference | targetKey: "other"}
          ] do
        assert %{"errors" => [_ | _]} = graphql(ctx.conn, @difference, invalid)
      end

      stub_difference_body(receipt, page)

      assert %{"data" => %{"docImportDifference" => detail}} =
               graphql(ctx.conn, @difference, difference)

      assert %{
               "base" => %{"status" => "absent", "value" => nil},
               "source" => %{"status" => "available", "truncated" => true, "value" => "正文片段"},
               "local" => %{"status" => "absent", "value" => nil}
             } = detail["body"]

      assert detail["articleTitle"] == %{
               "base" => %{"status" => "absent", "value" => nil},
               "source" => %{"status" => "available", "value" => "Intro"},
               "local" => %{"status" => "absent", "value" => nil}
             }

      assert %{"status" => "available", "value" => %{"nodeKey" => "intro"}} =
               detail["navigation"]["source"]

      assert %{"status" => "available", "value" => []} = detail["assets"]["source"]

      assert digest_value == page["normalizedContentDigest"]

      assert projected == selected["plan"]
      private_fields = ~w(plannedNodeId plannedArticleId retained)
      assert Enum.all?(frozen["operations"], &is_binary(&1["plannedNodeId"]))

      assert [%{"plannedArticleId" => article_id}] =
               Enum.filter(frozen["operations"], &(&1["nodeType"] == "page"))

      assert {:ok, ^article_id} = Ecto.UUID.cast(article_id)

      for row <- projected["operations"], field <- private_fields do
        refute Map.has_key?(row, field)
      end

      assert projected ==
               Map.update!(frozen, "operations", fn rows ->
                 Enum.map(rows, fn row ->
                   assert is_nil(row["retained"])
                   Map.drop(row, private_fields)
                 end)
               end)

      assert Base.encode16(:crypto.hash(:sha256, payload), case: :lower) == digest
      refute Map.has_key?(selected, "payload")
      refute Map.has_key?(selected, "planDigest")
      refute Map.has_key?(selected, "datasetRef")
      assert ref == receipt.datasetRef

      assert %{"errorCode" => "import_input_invalid"} =
               callback(service(ctx), "plan", %{jobId: id, planRevision: 0}, 400)

      assert %{"errorCode" => "import_service_principal_invalid"} =
               callback(
                 service(ctx, %{"sub" => "service:other"}),
                 "plan",
                 %{jobId: id, planRevision: 1},
                 401
               )

      assert %{"data" => %{"selectDocImportTargets" => %{"planRevision" => 2}}} =
               graphql(ctx.conn, @select, %{vars | planRevision: 1})

      assert %{"errorCode" => _} =
               callback(service(ctx), "plan", %{jobId: id, planRevision: 1}, 409)

      confirm = Map.take(vars, [:community, :jobId, :planRevision, :decisions])
      confirm = Map.put(confirm, :commandId, Ecto.UUID.generate())
      assert %{"errors" => [_ | _]} = graphql(ctx.conn, @confirm, confirm)

      approved = %{confirm | planRevision: 2, commandId: Ecto.UUID.generate()}

      assert %{"data" => %{"confirmDocImport" => %{"status" => "processing"}}} =
               result =
               graphql(ctx.conn, @confirm, approved)

      assert graphql(ctx.conn, @confirm, approved) == result
      assert %{"errors" => [_ | _]} = graphql(ctx.conn, @confirm, %{approved | decisions: []})

      assert %{"plan" => %{"units" => [%{"unitId" => unit}]}, "planDigest" => digest} =
               callback(service(ctx), "plan", %{jobId: id, planRevision: 2}, 200)

      claim = %{
        jobId: id,
        phase: "apply",
        attempt: 1,
        planRevision: 2,
        unitId: unit,
        instanceId: "import-#{id}-apply-1-2-#{unit}"
      }

      assert %{
               "claimed" => true,
               "planDigest" => ^digest,
               "datasetDigest" => dataset_digest,
               "datasetRef" => ^ref,
               "expiresAt" => expires,
               "references" => %{
                 "intro" => %{"sourceCollectionKey" => "docs", "links" => [], "assets" => %{}}
               }
             } = credentials = callback(service(ctx), "claim", claim, 200)

      assert dataset_digest == receipt.datasetDigest
      assert {:ok, _, _} = DateTime.from_iso8601(expires)
      assert callback(service(ctx), "claim", claim, 200) == credentials

      image =
        Map.merge(claim, %{
          datasetDigest: dataset_digest,
          planDigest: digest,
          targetKey: "docs",
          contentKey: "intro",
          assetKey: "unlisted"
        })

      header = Jason.encode!(image)
      duplicate = String.replace_prefix(header, "{", ~s({"assetKey":"other",))

      assert %{"errorCode" => "import_input_invalid"} =
               service(ctx)
               |> put_req_header("content-type", "application/octet-stream")
               |> put_req_header("x-import-asset", duplicate)
               |> post("/internal/import/assets", <<1, 2, 3>>)
               |> json_response(400)

      assert %{"errorCode" => "import_intent_conflict"} = upload_image(service(ctx), image, 409)

      assert %{"errorCode" => "import_attempt_unknown"} =
               upload_image(
                 service(ctx),
                 %{image | attempt: 2, instanceId: "import-#{id}-apply-2-2-#{unit}"},
                 409
               )
    end

    test "提交诊断只记录固定阶段和安全错误码", ctx do
      id = Ecto.UUID.generate()
      unit = Ecto.UUID.generate()
      digest = String.duplicate("a", 64)

      input = %{
        jobId: id,
        phase: "apply",
        attempt: 1,
        planRevision: 1,
        unitId: unit,
        instanceId: "import-#{id}-apply-1-1-#{unit}",
        datasetDigest: digest,
        planDigest: digest
      }

      log =
        capture_log(fn ->
          assert %{"errorCode" => "import_service_principal_invalid"} =
                   callback(ctx.conn, "apply", input, 401)

          assert %{"errorCode" => "import_input_invalid"} =
                   callback(
                     service(ctx),
                     "apply",
                     Map.put(input, :actorId, "private-marker"),
                     400
                   )

          assert %{"errorCode" => "import_job_not_found"} =
                   callback(service(ctx), "apply", input, 404)
        end)

      assert log =~ "doc_import_apply stage=principal outcome=denied status=401"
      assert log =~ "doc_import_apply stage=execution outcome=denied status=400"

      assert log =~
               "doc_import_apply stage=commit outcome=denied status=404 code=import_job_not_found"

      refute log =~ "private-marker"
      refute log =~ digest
      refute log =~ "Bearer "
    end

    test "暂存和导出在通用解析前拒绝危险键、过深结构和非法 UTF-8" do
      alias GroupherServerWeb.Middleware.ImportStageBody

      nested = String.duplicate("[", 65) <> "0" <> String.duplicate("]", 65)

      requests = [
        ~s({"nested":{"__proto__":1}}),
        ~s({"nested":[{"constructor":1}]}),
        ~s({"nested":{"prototype":1}}),
        ~s({"nested":) <> nested <> "}",
        <<123, 34, 255, 34, 58, 49, 125>>
      ]

      for path <- [
            "/internal/import/stage",
            "/api/docs/export/prepare",
            "/api/docs/export/download"
          ],
          raw <- requests do
        conn =
          Plug.Test.conn(:post, path, raw)
          |> put_req_header("content-type", "application/json")
          |> ImportStageBody.call([])

        assert conn.halted
        assert conn.status == 400

        assert Jason.decode!(conn.resp_body) == %{
                 "errorCode" => "import_input_invalid",
                 "retryable" => false
               }
      end
    end

    test "暂存限制原始字节并拒绝重复键和客户端自报长度", ctx do
      for raw <- [
            ~s({"items":[{"bodyBag":{"json":"a","json":"b"}}]}),
            ~s({"items":[],"items":[]}),
            String.duplicate(" ", 6 * 1024 * 1024) <> "{}"
          ] do
        assert %{"errorCode" => "import_input_invalid", "retryable" => false} =
                 service(ctx)
                 |> put_req_header("content-type", "application/json")
                 |> post("/internal/import/stage", raw)
                 |> json_response(400)
      end

      unit = Ecto.UUID.generate()
      id = Ecto.UUID.generate()
      digest = String.duplicate("a", 64)

      input = %{
        jobId: id,
        phase: "apply",
        attempt: 1,
        planRevision: 1,
        unitId: unit,
        instanceId: "import-#{id}-apply-1-1-#{unit}",
        datasetDigest: digest,
        planDigest: digest
      }

      item = %{contentKey: "intro", sourceDigest: digest, skipped: %{code: "content_too_large"}}
      stage = Map.put(input, :items, [item])

      assert %{"errorCode" => "import_input_invalid"} =
               callback(service(ctx), "stage", Map.put(stage, :requestBytes, 1), 400)

      assert %{"errorCode" => "import_input_invalid"} =
               callback(service(ctx), "stage", %{stage | items: [item, item]}, 400)

      for path <- ["resume", "apply"] do
        assert %{"errorCode" => "import_input_invalid"} =
                 callback(service(ctx), path, Map.put(input, :actorId, 1), 400)

        assert %{"errorCode" => "import_service_principal_invalid"} =
                 callback(service(ctx, %{"sub" => "service:other"}), path, input, 401)
      end
    end

    test "同一服务轮换令牌后恢复领取，失败重放和重试不重复推进", ctx do
      id = start(ctx)["jobId"]
      body = identity(id, 1)

      assert %{"claimed" => true, "source" => source, "expiresAt" => _} =
               claimed =
               callback(service(ctx), "claim", body, 200)

      assert source["repo"] == "acme/docs"
      assert callback(service(ctx), "claim", body, 200) == claimed

      assert %{"errorCode" => _} =
               callback(service(ctx), "claim", %{body | instanceId: "wrong-instance"}, 400)

      assert %{"errorCode" => "import_service_principal_invalid"} =
               callback(service(ctx, %{"sub" => "service:other"}), "claim", body, 401)

      invalid_proof = %{completion(ctx, body) | completionProof: String.duplicate("0", 64)}

      assert %{"errorCode" => "import_proof_invalid"} =
               callback(service(ctx), "complete", invalid_proof, 409)

      oversized = %{invalid_proof | manifest: String.duplicate("a", 2_097_153)}

      assert %{"errorCode" => "import_input_invalid"} =
               callback(service(ctx), "complete", oversized, 400)

      failure = Map.merge(body, %{errorCode: "doc_import_workflow_failed", retryable: true})

      assert %{"errorCode" => "import_service_principal_invalid"} =
               callback(service(ctx, %{"sub" => "service:other"}), "fail", failure, 401)

      assert %{"status" => "failed", "retryable" => true} =
               failed =
               callback(service(ctx), "fail", failure, 200)

      generation = failed["retryGeneration"]
      assert is_binary(generation) and generation != ""

      assert %{"data" => %{"importJob" => %{"retryGeneration" => ^generation}}} =
               graphql(ctx.conn, @job, %{community: ctx.community.slug, jobId: id})

      assert callback(service(ctx), "fail", failure, 200) == failed

      assert %{"errorCode" => "import_intent_conflict"} =
               callback(service(ctx), "fail", %{failure | retryable: false}, 409)

      vars = %{
        community: ctx.community.slug,
        jobId: id,
        commandId: Ecto.UUID.generate(),
        retryGeneration: generation
      }

      delayed = %{vars | commandId: Ecto.UUID.generate()}

      assert %{"errors" => [_ | _]} =
               graphql(ctx.conn, @retry, Map.delete(vars, :retryGeneration))

      assert %{
               "data" => %{
                 "retryDocImport" => %{"status" => "analyzing", "retryGeneration" => nil}
               }
             } =
               graphql(ctx.conn, @retry, vars)

      assert %{"errorCode" => "import_attempt_stale"} = callback(service(ctx), "claim", body, 409)
      assert %{"claimed" => true} = callback(service(ctx), "claim", identity(id, 2), 200)
      next_failure = Map.merge(identity(id, 2), Map.take(failure, [:errorCode, :retryable]))

      assert %{"retryGeneration" => next_generation, "planRevision" => revision} =
               callback(service(ctx), "fail", next_failure, 200)

      assert is_binary(next_generation) and next_generation != generation
      assert revision == failed["planRevision"]

      for stale <- [delayed, %{vars | retryGeneration: next_generation}] do
        assert %{"errors" => [%{"extensions" => %{"reasonCode" => "import_intent_conflict"}}]} =
                 graphql(ctx.conn, @retry, stale)
      end

      assert %{"data" => %{"retryDocImport" => %{"retryGeneration" => ^next_generation}}} =
               graphql(ctx.conn, @retry, vars)

      assert %{"data" => %{"importJob" => %{"retryGeneration" => ^next_generation}}} =
               graphql(ctx.conn, @job, Map.delete(vars, :commandId))

      assert %{"data" => %{"cancelDocImport" => %{"status" => "cancelled"}}} =
               graphql(ctx.conn, @cancel, Map.delete(vars, :commandId))

      assert %{"errorCode" => "import_attempt_stale"} =
               callback(service(ctx), "claim", identity(id, 2), 409)
    end
  end

  defp stub_difference_body(receipt, page) do
    alias CMS.Import.Dispatch

    previous = Application.get_env(:groupher_server, Dispatch)
    cache = :groupher_service_token_cache
    key = {"https://import.groupher.com/internal/import/dispatch", ["import:dispatch"]}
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

    Req.Test.expect(__MODULE__, fn conn ->
      assert conn.request_path == "/internal/import/difference-body"
      assert {:ok, bytes, _} = Plug.Conn.read_body(conn)
      input = Jason.decode!(bytes)

      assert Map.keys(input) |> Enum.sort() ==
               ~w(contentKey datasetDigest expiresAt instanceId normalizedContentDigest)

      assert input["datasetDigest"] == receipt.datasetDigest
      assert input["instanceId"] == receipt.instanceId
      assert input["contentKey"] == page["contentKey"]
      assert input["normalizedContentDigest"] == page["normalizedContentDigest"]
      assert {:ok, _, 0} = DateTime.from_iso8601(input["expiresAt"])
      Req.Test.json(conn, %{text: "正文片段", truncated: true})
    end)
  end

  defp completion(ctx, body) do
    revision = String.duplicate("b", 40)
    ref = "import/previews/#{body.instanceId}/dataset/manifest.json"
    content_digest = String.duplicate("a", 64)

    manifest =
      Jason.encode!(%{
        schemaVersion: 2,
        source: Map.put(ctx.input.source, :revision, revision),
        parserVersion: "v1",
        codecVersion: "plate-v1",
        collections: [
          %{
            sourceCollectionKey: "docs",
            title: "Docs",
            slug: "docs",
            tabs: [
              %{
                nodeKey: "guide",
                title: "Guide",
                groups: [
                  %{
                    nodeKey: "start",
                    title: "Start",
                    pages: [
                      %{
                        type: "page",
                        nodeKey: "intro",
                        contentKey: "intro",
                        title: "Intro",
                        hidden: false,
                        unlisted: false
                      }
                    ]
                  }
                ]
              }
            ],
            pins: []
          }
        ],
        contents: [
          %{
            contentKey: "intro",
            title: "Intro",
            bodyRef: "content/intro.json",
            sourceDigest: content_digest,
            normalizedContentDigest: content_digest,
            identity: "unresolved",
            links: [],
            assetKeys: []
          }
        ],
        assets: [],
        diagnostics: []
      })

    digest = :crypto.hash(:sha256, manifest) |> Base.encode16(case: :lower)

    Map.merge(body, %{
      datasetRef: ref,
      datasetDigest: digest,
      sourceRevision: revision,
      manifest: manifest,
      completionProof: sign(ctx, [body.instanceId, ref, digest, revision])
    })
  end

  defp sign(ctx, fields) do
    :crypto.mac(:hmac, :sha256, ctx.secret, Jason.encode!(fields)) |> Base.encode16(case: :lower)
  end

  defp import_user(actor, community, permissions \\ %{"doc.import" => true}) do
    simu_conn(:user, actor,
      passport: %{
        global: %{is_root: false, permissions: %{}},
        communities: %{community.slug => %{permissions: permissions}},
        community_permissions: %{}
      }
    )
  end

  defp start(ctx) do
    assert %{"data" => %{"startDocImport" => job}} = graphql(ctx.conn, @start, ctx.input)
    job
  end

  defp graphql(conn, query, variables) do
    conn |> post("/graphql", query: query, variables: variables) |> json_response(200)
  end

  defp identity(id, attempt) do
    %{
      jobId: id,
      phase: "analyze",
      attempt: attempt,
      instanceId: "import-#{id}-analyze-#{attempt}"
    }
  end

  defp upload_image(conn, header, status) do
    conn
    |> put_req_header("content-type", "application/octet-stream")
    |> put_req_header("x-import-asset", Jason.encode!(header))
    |> post("/internal/import/assets", <<1, 2, 3>>)
    |> json_response(status)
  end

  defp callback(conn, action, body, status) do
    conn
    |> put_req_header("content-type", "application/json")
    |> post("/internal/import/#{action}", Jason.encode!(body))
    |> json_response(status)
  end

  defp service(%{signer: {key, kid}}, overrides \\ %{}) do
    now = DateTime.to_unix(DateTime.utc_now())

    claims = %{
      "aud" => "phoenix:import-api",
      "sub" => "service:import",
      "scope" => "import:write",
      "iss" => "https://auth.test",
      "jti" => Ecto.UUID.generate(),
      "iat" => now,
      "nbf" => now,
      "exp" => now + 60
    }

    headers = %{"typ" => "service_access+jwt", "alg" => "RS256", "kid" => kid}
    signed = JOSE.JWT.sign(key, headers, Map.merge(claims, overrides))
    {_, token} = JOSE.JWS.compact(signed)
    put_req_header(build_conn(), "authorization", "Bearer #{token}")
  end
end
