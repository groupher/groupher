defmodule GroupherServer.CMS.Import.BatchStagingTest do
  use GroupherServer.TestMate, async: false

  alias CMS.Artiment.BodyBag
  alias CMS.Import.{Datasets, ServicePrincipal, Staging}
  alias CMS.Import.Model.{Connection, Dataset, Job, Plan}
  alias CMS.Import.Model.Job.{Attempt, Body, Item, Target}
  alias CMS.Import.Staging.{Input, Progress}

  @digest String.duplicate("a", 64)
  @counts %{"total" => 4, "pending" => 4, "ready" => 0, "failed" => 0, "skipped" => 0}

  test "批次条数、正文和请求字节边界在入库前校验" do
    key = identity(Ecto.UUID.generate(), Ecto.UUID.generate())
    items = Enum.map(1..4, &body("doc-#{&1}"))
    input = batch(key, items)
    assert {:ok, ^key, rows} = Input.stage(input)
    assert length(rows) == 4

    assert {:ok, _, _} = Input.stage(%{input | request_bytes: 6 * 1_024 * 1_024})

    assert {:error, :import_input_invalid} =
             Input.stage(%{input | request_bytes: 6 * 1_024 * 1_024 + 1})

    for invalid <- [[], items ++ [body("fifth")], [hd(items), hd(items)]] do
      assert {:error, :import_input_invalid} = Input.stage(batch(key, invalid))
    end

    large = put_in(hd(items), [:body_bag, "html"], String.duplicate("a", 5 * 1_024 * 1_024))
    assert {:error, :import_input_invalid} = Input.stage(batch(key, [large]))
    assert {:error, :import_input_invalid} = Input.stage(Map.put(input, :actor_id, 42))
    assert {:error, :import_input_invalid} = Input.stage(%{input | instance_id: "other"})
  end

  test "单篇 5 MiB 为含边界上限，两篇总量超限要求拆批" do
    key = identity(Ecto.UUID.generate(), Ecto.UUID.generate())
    item = body("a")
    mib = 1024 * 1024
    raw = item.body_bag

    bag = %{
      raw
      | "html" => String.duplicate("a", 2 * mib),
        "markdown" => String.duplicate("b", 2 * mib)
    }

    padding = 5 * mib - byte_size(Jason.encode!(bag))
    bag = %{bag | "json" => bag["json"] <> String.duplicate(" ", padding)}
    assert byte_size(Jason.encode!(bag)) == 5 * mib
    assert {:ok, _, _} = Input.stage(batch(key, [%{item | body_bag: bag}]))

    over = %{bag | "json" => bag["json"] <> " "}
    assert {:error, :import_input_invalid} = Input.stage(batch(key, [%{item | body_bag: over}]))

    second = %{body("b") | body_bag: bag}

    assert {:error, :import_input_invalid} =
             Input.stage(batch(key, [%{item | body_bag: bag}, second]))
  end

  test "完整结果摘要区分派生字段变更，单元计数按新增结果增量推进" do
    key = identity(Ecto.UUID.generate(), Ecto.UUID.generate())
    original = body("a")
    changed = put_in(original, [:body_bag, "html"], "<p>Changed</p>")
    assert {:ok, _, [first]} = Input.stage(batch(key, [original]))
    assert {:ok, _, [second]} = Input.stage(batch(key, [changed]))
    refute first.result_digest == second.result_digest

    progress = %{"units" => %{key.unit_id => @counts}, "bodies" => @counts}
    assert {:ok, after_batch} = Progress.advance(progress, key.unit_id, [first])
    assert after_batch["bodies"]["ready"] == 1
    assert after_batch["units"][key.unit_id]["pending"] == 3

    assert {:error, :import_intent_conflict} =
             Progress.advance(progress, key.unit_id, List.duplicate(first, 5))
  end

  describe "持久化单元" do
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

      now = DateTime.utc_now(:second)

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

      unit = Ecto.UUID.generate()

      manifest =
        Jason.encode!(%{
          "contents" => Enum.map(~w(a b c d), &%{"contentKey" => &1, "sourceDigest" => @digest})
        })

      job =
        Repo.insert!(
          Job.changeset(%Job{}, %{
            community_id: community.id,
            actor_id: actor.id,
            connection_id: connection.id,
            command_id: Ecto.UUID.generate(),
            source_info: %{"platform" => "github"},
            expires_at: DateTime.add(now, 3600),
            status: :processing,
            plan_revision: 1,
            dataset_digest: Datasets.digest(manifest),
            progress: %{"units" => %{unit => @counts}, "bodies" => @counts}
          })
        )

      Repo.insert!(%Dataset{job_id: job.id, manifest: manifest, blockers: []})
      {:ok, selected} = CMS.Docs.Collections.ensure_default(community)

      Repo.insert!(%Target{
        job_id: job.id,
        community_id: community.id,
        plan_revision: 1,
        target_key: "desktop",
        source_collection_keys: ["desktop"],
        collection_id: selected.docs_collection_id,
        target_revision: "0"
      })

      operations =
        for name <- ~w(a b c d) do
          %{"targetKey" => "desktop", "contentDecision" => "create", "contentKey" => name}
        end

      plan = %{
        "conflicts" => [],
        "units" => [%{"unitId" => unit, "targetKeys" => ["desktop"]}],
        "operations" => operations
      }

      payload =
        Jason.encode!(%{
          "jobId" => job.hash_id,
          "planRevision" => 1,
          "datasetDigest" => job.dataset_digest,
          "plan" => plan,
          "bindings" => []
        })

      digest = Datasets.digest(payload)
      Repo.insert!(%Plan{job_id: job.id, plan_revision: 1, digest: digest, payload: payload})

      key = %{
        identity(job.hash_id, unit)
        | dataset_digest: job.dataset_digest,
          plan_digest: digest
      }

      claim(job, key)

      entries =
        for name <- ~w(a b c d) do
          %{
            job_id: job.id,
            plan_revision: 1,
            unit_id: unit,
            content_key: name,
            source_digest: @digest,
            content_status: :pending,
            inserted_at: now,
            updated_at: now
          }
        end

      Repo.insert_all(Item, entries)
      %{job: job, key: key, principal: principal()}
    end

    test "同批重放不重复写入，续传只取缺失项，末批核对各结果计数", ctx do
      first = batch(ctx.key, [body("b"), body("a")])

      assert {:ok, %{staged: ["b", "a"], counts: %{"ready" => 2}}} =
               Staging.stage(ctx.principal, first)

      before = Repo.get!(Job, ctx.job.id)
      assert {:ok, %{staged: [], replayed: ["b", "a"]}} = Staging.stage(ctx.principal, first)
      assert Repo.get!(Job, ctx.job.id) == before
      assert {:ok, %{pending_keys: ["c", "d"]}} = Staging.resume(ctx.principal, ctx.key)

      skipped = %{content_key: "c", source_digest: @digest, skipped: %{code: "content_too_large"}}

      failed = %{
        content_key: "d",
        source_digest: @digest,
        failed: %{code: "invalid_content", message: "Conversion failed", stage: "conversion"}
      }

      assert {:ok, %{counts: counts}} =
               Staging.stage(ctx.principal, batch(ctx.key, [skipped, failed]))

      assert counts == %{
               "total" => 4,
               "ready" => 2,
               "failed" => 1,
               "skipped" => 1,
               "pending" => 0
             }

      assert {:ok, %{pending_keys: []}} = Staging.resume(ctx.principal, ctx.key)
      assert length(Repo.all_by(Body, job_id: ctx.job.id)) == 2
    end

    test "提交前重新核对计划、正文与结果摘要，损坏正文不允许应用", ctx do
      items = Enum.map(~w(a b c d), &body/1)
      assert {:ok, _} = Staging.stage(ctx.principal, batch(ctx.key, items))
      job = Repo.get!(Job, ctx.job.id)
      attempt = Repo.get_by!(Attempt, instance_id: ctx.key.instance_id)

      assert {:ok, bodies} = Repo.transact_result(fn -> Staging.lock_ready(job, attempt) end)
      assert Enum.sort(Map.keys(bodies)) == ~w(a b c d)
      assert bodies["a"] == body("a").body_bag

      stored = hd(Repo.all_by(Body, job_id: job.id))
      changed = Map.put(stored.body_bag, "html", "<p>Altered</p>")
      Repo.update!(Ecto.Changeset.change(stored, body_bag: changed))

      assert {:error, :import_intent_conflict} =
               Repo.transact_result(fn -> Staging.lock_ready(job, attempt) end)
    end

    test "异文、越界条目、错主体和迟到尝试都不能推进进度", ctx do
      assert {:ok, _} = Staging.stage(ctx.principal, batch(ctx.key, [body("a")]))
      before = Repo.get!(Job, ctx.job.id)
      changed = put_in(body("a"), [:body_bag, "html"], "<p>Other</p>")

      assert {:error, :import_intent_conflict} =
               Staging.stage(ctx.principal, batch(ctx.key, [body("b"), changed]))

      assert {:error, :import_input_invalid} =
               Staging.stage(ctx.principal, batch(ctx.key, [body("b"), body("unknown")]))

      wrong_subject = principal("another")

      assert {:error, %{reason: :import_service_principal_invalid, code: 4585, retryable: false}} =
               Staging.stage(wrong_subject, batch(ctx.key, [body("b")]))

      assert {:error, %{reason: :import_service_principal_invalid, code: 4585, retryable: false}} =
               Staging.resume(wrong_subject, ctx.key)

      next = %{
        ctx.key
        | attempt: 2,
          instance_id: "import-#{ctx.job.hash_id}-apply-2-1-#{ctx.key.unit_id}"
      }

      assert {:error, :import_attempt_unknown} = Staging.resume(ctx.principal, next)
      claim(ctx.job, next)

      assert {:error, :import_attempt_stale} =
               Staging.stage(ctx.principal, batch(ctx.key, [body("b")]))

      assert {:ok, %{pending_keys: ["b", "c", "d"]}} = Staging.resume(ctx.principal, next)
      assert Repo.get!(Job, ctx.job.id) == before
      assert length(Repo.all_by(Body, job_id: ctx.job.id)) == 1
    end
  end

  defp principal(subject \\ "service:import") do
    {:ok, principal} =
      ServicePrincipal.new(%{
        audience: "phoenix:import-api",
        scopes: MapSet.new(["import:write"]),
        token_id: Ecto.UUID.generate(),
        subject: subject
      })

    principal
  end

  defp identity(job_id, unit_id, attempt \\ 1) do
    %{
      job_id: job_id,
      phase: "apply",
      plan_revision: 1,
      unit_id: unit_id,
      attempt: attempt,
      instance_id: "import-#{job_id}-apply-#{attempt}-1-#{unit_id}",
      dataset_digest: @digest,
      plan_digest: @digest
    }
  end

  defp claim(job, key) do
    attrs =
      Map.merge(key, %{
        job_id: job.id,
        command_id: Ecto.UUID.generate(),
        status: :claimed,
        subject: "service:import"
      })

    Repo.insert!(Attempt.changeset(%Attempt{}, attrs))
  end

  defp batch(key, items) do
    input = Map.put(key, :items, items)
    Map.put(input, :request_bytes, byte_size(Jason.encode!(input)))
  end

  defp body(key) do
    bag =
      BodyBag.empty_doc()
      |> Map.drop([:plain_text, :body_hash, :schema_version])
      |> Map.merge(%{
        plainText: "",
        bodyHash: BodyBag.empty_doc().body_hash,
        schemaVersion: BodyBag.schema_version()
      })
      |> Jason.encode!()
      |> Jason.decode!()

    %{content_key: key, source_digest: @digest, body_bag: bag}
  end
end
