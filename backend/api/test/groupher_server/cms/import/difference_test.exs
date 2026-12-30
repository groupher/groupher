defmodule GroupherServer.CMS.Import.DifferenceTest do
  use GroupherServer.TestMate, async: false

  import GroupherServer.CMS.Import.FlowHelpers
  alias CMS.Import.{Difference, Dispatch}
  alias CMS.Import.Model.{CollectionMapping, ContentMapping, Job, NavigationMapping}
  alias CMS.Model.{ArticlePublic, ArticlePublicBody, CommunityAdmin, DocsTreeNode}

  @cache :groupher_service_token_cache
  @token_key {"https://import.groupher.com/internal/import/dispatch", ["import:dispatch"]}

  setup do
    secret()
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    {:ok, site} = CMS.Docs.Collections.ensure_default(community)
    {:ok, actor} = db_insert(:user)

    simu_conn(:user, actor,
      passport: %{
        global: %{is_root: false, permissions: %{}},
        communities: %{
          site.slug => %{permissions: %{"doc.import" => true, "doc.queue.configure" => true}}
        },
        community_permissions: %{}
      }
    )

    reviewed = review(site, actor)
    job = select(site, actor, reviewed, [target(site)])

    input = %{
      plan_revision: job.plan_revision,
      target_key: "desktop",
      source_collection_key: "manual",
      node_key: "intro",
      content_key: "intro"
    }

    stub_transport()
    %{site: site, actor: actor, job: job, input: input}
  end

  test "只按冻结操作读取纯文本，保留截断状态和无基线标志", ctx do
    row = Repo.get_by!(Job, hash_id: ctx.job.job_id)

    Req.Test.expect(__MODULE__, fn conn ->
      refute Repo.in_transaction?()
      assert conn.request_path == "/internal/import/difference-body"
      assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer fixture"]
      {:ok, bytes, conn} = Plug.Conn.read_body(conn)

      assert Jason.decode!(bytes) == %{
               "instanceId" => "import-#{row.hash_id}-analyze-1",
               "datasetDigest" => row.dataset_digest,
               "contentKey" => "intro",
               "normalizedContentDigest" => CMS.Import.Datasets.digest("intro"),
               "expiresAt" => DateTime.to_iso8601(row.expires_at)
             }

      Plug.Conn.send_resp(conn, 200, Jason.encode!(%{text: "<b>纯文本</b>", truncated: true}))
    end)

    assert {:ok, detail} = read(ctx)
    assert detail.body.source == %{status: "available", value: "<b>纯文本</b>", truncated: true}
    assert detail.body.base == %{status: "absent", value: nil, truncated: false}
    assert detail.body.local == detail.body.base
    assert detail.article_title.source.value == "intro"
    assert detail.article_title.base == detail.body.base
    assert detail.article_title.local == detail.body.local
    assert detail.navigation.source.value["nodeKey"] == "intro"
    assert detail.assets.source.value == []
    refute String.contains?(Jason.encode!(detail), row.dataset_ref)
  end

  test "错误操作、异主、旧计划及过期任务在访问 Worker 前拒绝", ctx do
    for changes <- [
          %{node_key: "wrong"},
          %{content_key: "wrong"},
          %{target_key: "wrong"},
          %{source_collection_key: "wrong"},
          %{plan_revision: ctx.job.plan_revision + 1}
        ] do
      assert {:error, :import_intent_conflict} =
               read(%{ctx | input: Map.merge(ctx.input, changes)})
    end

    {:ok, stranger} = db_insert(:user)
    assert {:error, _} = read(%{ctx | actor: stranger})
    job = Repo.get_by!(Job, hash_id: ctx.job.job_id)

    Repo.update!(
      Ecto.Changeset.change(job, expires_at: DateTime.add(DateTime.utc_now(:second), -1))
    )

    assert {:error, :import_attempt_stale} = read(ctx)
  end

  test "对象缺失和过期分别标记，凭据错误拒绝整项", ctx do
    for {code, error, status} <- [
          {404, "import_job_not_found", "unavailable"},
          {409, "import_attempt_stale", "expired"}
        ] do
      Req.Test.expect(__MODULE__, fn conn ->
        Plug.Conn.send_resp(conn, code, Jason.encode!(%{errorCode: error}))
      end)

      assert {:ok, %{body: %{source: %{status: ^status, value: nil, truncated: false}}}} =
               read(ctx)
    end

    Req.Test.expect(__MODULE__, fn conn ->
      Plug.Conn.send_resp(conn, 409, Jason.encode!(%{errorCode: "import_proof_invalid"}))
    end)

    assert {:error, :import_proof_invalid} = read(ctx)
  end

  test "只有完整基线摘要可取回旧正文，导航基线独立于正文", ctx do
    {_, doc, _, _} = mock_article(:doc, ctx.site, ctx.actor)

    page =
      Repo.get_by!(DocsTreeNode,
        collection_id: ctx.site.docs_collection_id,
        stage: :draft,
        doc_id: doc.id
      )

    prior = Repo.get_by!(Job, hash_id: ctx.job.job_id)
    public = Repo.get!(ArticlePublicBody, doc.id)
    {:ok, {manifest, _}} = CMS.Import.Datasets.read(prior)
    [content] = manifest["contents"]

    mapping =
      Repo.insert!(%CollectionMapping{
        community_id: ctx.site.id,
        connection_id: prior.connection_id,
        collection_id: ctx.site.docs_collection_id,
        source_collection_key: "manual"
      })

    navigation = %{"nodeType" => "page", "nodeKey" => "intro", "title" => "旧目录"}

    Repo.insert!(%NavigationMapping{
      collection_mapping_id: mapping.id,
      node_key: "intro",
      node_type: "page",
      tree_node_id: page.node_id,
      content_key: "intro",
      navigation_digest: CMS.Import.Datasets.digest("old"),
      navigation_baseline: navigation
    })

    baseline = %{
      "sourceTitle" => "旧文章",
      "sourceRevision" => manifest["source"]["revision"],
      "sourceDigest" => content["sourceDigest"],
      "normalizedContentDigest" => content["normalizedContentDigest"],
      "codecVersion" => "plate-v1",
      "baseRef" => prior.dataset_ref <> ":" <> content["bodyRef"],
      "assetDigests" => %{},
      "localDigest" => CMS.Import.Datasets.digest(public.json),
      "contentVersionRef" => public.snapshot_id
    }

    row =
      Repo.insert!(%ContentMapping{
        community_id: ctx.site.id,
        connection_id: prior.connection_id,
        collection_id: ctx.site.docs_collection_id,
        content_key: "intro",
        article_id: doc.id,
        revision: 1,
        baseline: baseline
      })

    selected = select(ctx.site, ctx.actor, ctx.job, [target(ctx.site)])
    ctx = %{ctx | job: selected, input: %{ctx.input | plan_revision: selected.plan_revision}}

    Req.Test.expect(__MODULE__, fn conn ->
      Plug.Conn.send_resp(conn, 200, Jason.encode!(%{text: "来源", truncated: false}))
    end)

    assert {:ok, detail} = read(ctx)
    assert detail.body.base.status == "unavailable"
    assert detail.article_title.base.value == "旧文章"
    assert detail.article_title.source.value == content["title"]

    assert detail.article_title.local.value ==
             Repo.get_by!(ArticlePublic, article_id: doc.id).title

    assert detail.navigation.base.value == navigation
    assert detail.body.local.value == public.plain_text

    baseline = Map.put(baseline, "datasetDigest", prior.dataset_digest)
    Repo.update!(Ecto.Changeset.change(row, baseline: baseline, revision: 2))
    assert {:error, :import_intent_conflict} = read(ctx)
    updated = select(ctx.site, ctx.actor, selected, [target(ctx.site)])
    ctx = %{ctx | job: updated, input: %{ctx.input | plan_revision: updated.plan_revision}}

    Req.Test.expect(__MODULE__, 2, fn conn ->
      Plug.Conn.send_resp(conn, 200, Jason.encode!(%{text: "基线", truncated: false}))
    end)

    assert {:ok, %{body: %{base: %{value: "基线", status: "available"}}}} = read(ctx)
  end

  test "读取期间撤销权限，丢弃已取回的正文", ctx do
    Req.Test.expect(__MODULE__, fn conn ->
      admin = Repo.get_by!(CommunityAdmin, community_id: ctx.site.id, user_id: ctx.actor.id)
      refute admin.is_lord

      Repo.update!(
        CommunityAdmin.changeset(admin, %{
          permissions: Map.delete(admin.permissions, "doc.import")
        })
      )

      Plug.Conn.send_resp(conn, 200, Jason.encode!(%{text: "私有正文", truncated: false}))
    end)

    assert {:error, :import_forbidden} = read(ctx)
  end

  defp read(ctx), do: Difference.read(ctx.site, ctx.job.job_id, ctx.actor, ctx.input)

  defp stub_transport do
    previous = Application.get_env(:groupher_server, Dispatch)
    tokens = :ets.lookup(@cache, @token_key)
    :ets.insert(@cache, {@token_key, "fixture", System.system_time(:second) + 600})

    Application.put_env(:groupher_server, Dispatch,
      origin: "https://import.example",
      plug: {Req.Test, __MODULE__}
    )

    on_exit(fn ->
      :ets.delete(@cache, @token_key)
      :ets.insert(@cache, tokens)

      if previous do
        Application.put_env(:groupher_server, Dispatch, previous)
      else
        Application.delete_env(:groupher_server, Dispatch)
      end
    end)
  end
end
