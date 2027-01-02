defmodule GroupherServer.CMS.Import.FlowHelpers do
  @moduledoc "通过 CMS 登录入口与服务回调构造已核验清单和冻结计划。"

  import Ecto.Query
  import ExUnit.Assertions
  alias GroupherServer.{CMS, EventHub, Repo, Support}
  alias CMS.Import.Datasets
  alias CMS.Import.Model.{CollectionMapping, ContentMapping, Job}
  alias EventHub.Model.{Event, WorkItem}

  def secret do
    previous = System.get_env("IMPORT_COMPLETION_SECRET")
    secret = Ecto.UUID.generate()
    System.put_env("IMPORT_COMPLETION_SECRET", secret)

    ExUnit.Callbacks.on_exit(fn ->
      if previous do
        System.put_env("IMPORT_COMPLETION_SECRET", previous)
      else
        System.delete_env("IMPORT_COMPLETION_SECRET")
      end
    end)

    secret
  end

  def committed_community(actor) do
    id = {__MODULE__, make_ref()}
    event = Keyword.fetch!(Repo.config(), :telemetry_prefix) ++ [:query]
    owner = self()

    :ok = :telemetry.attach(id, event, &__MODULE__.record_failure/4, owner)

    try do
      case Support.Factory.mock_community(actor) do
        {:ok, site} ->
          site

        {:error, reason} ->
          details =
            receive do
              {:fixture_failure, error} -> error
            after
              0 -> :no_query_error
            end

          flunk("创建并发夹具失败 #{inspect(reason)} #{inspect(details)}")
      end
    after
      :telemetry.detach(id)
    end
  end

  def delete_committed_fixture(site) do
    Repo.transact_result(fn ->
      # 社区级联删除任务，但独立的派发事实只通过 operation_ref 关联任务。
      job_ids = Repo.all(from(j in Job, where: j.community_id == ^site.id, select: j.hash_id))

      events =
        from(e in Event,
          where: e.operation_ref in ^job_ids,
          where: e.type in ["doc_import_requested", "doc_import_preview_requested"]
        )

      Repo.delete_all(
        from(w in WorkItem, where: w.event_id in subquery(from(e in events, select: e.id)))
      )

      Repo.delete_all(events)
      refute Repo.exists?(events)

      # 导航映射和保留决定由数据库级联删除，先解除集合及正文对连接的引用。
      for schema <- [CollectionMapping, ContentMapping] do
        Repo.delete_all(from(m in schema, where: m.community_id == ^site.id))
      end

      # 先级联回收本夹具任务及其 targets，避免社区级联顺序先删除被引用集合。
      Repo.delete_all(from(j in Job, where: j.community_id == ^site.id))

      CMS.Seeds.FullCommunity.delete(site.slug)
    end)
  end

  def record_failure(_, _, %{result: {:error, error}, query: query}, owner)
      when owner == self() do
    details =
      case error do
        %Postgrex.Error{postgres: fields} ->
          Map.take(fields, [:code, :pg_code, :table, :constraint, :routine])

        %DBConnection.ConnectionError{} ->
          :connection_error

        _ ->
          :other_error
      end

    send(owner, {:fixture_failure, {details, String.slice(query, 0, 100)}})
  end

  def record_failure(_, _, _, _), do: :ok

  def claims do
    %{
      audience: "phoenix:import-api",
      subject: "service:import",
      token_id: Ecto.UUID.generate(),
      scopes: MapSet.new(["import:write"])
    }
  end

  def principal do
    assert {:ok, principal} = CMS.build_import_service_principal(claims())
    principal
  end

  def start_input do
    %{
      command_id: Ecto.UUID.generate(),
      source: %{platform: "github", repo: "acme/docs", branch: "main", content_root: "docs"}
    }
  end

  def start(site, actor) do
    assert {:ok, %{status: :analyzing} = job} = CMS.start_doc_import(site, actor, start_input())
    job
  end

  def key(job, attempt \\ 1) do
    %{
      job_id: job.job_id,
      phase: "analyze",
      attempt: attempt,
      instance_id: "import-#{job.job_id}-analyze-#{attempt}"
    }
  end

  def claim(job) do
    key = key(job)
    assert {:ok, %{claimed: true}} = CMS.claim_doc_import(principal(), key)
    key
  end

  def dataset(keys \\ ["intro"]) do
    pages =
      for key <- keys do
        %{"type" => "page", "nodeKey" => key, "title" => key, "contentKey" => key}
      end

    group = %{"nodeKey" => "group", "title" => "Guide", "pages" => pages}
    tab = %{"nodeKey" => "tab", "title" => "Docs", "groups" => [group]}

    collection = %{
      "sourceCollectionKey" => "manual",
      "title" => "Manual",
      "slug" => "manual",
      "tabs" => [tab],
      "pins" => []
    }

    contents =
      for key <- keys do
        %{
          "contentKey" => key,
          "bodyRef" => "contents/#{key}.json",
          "title" => key,
          "sourceDigest" => Datasets.digest(key),
          "normalizedContentDigest" => Datasets.digest(key),
          "links" => [],
          "assetKeys" => []
        }
      end

    %{
      "schemaVersion" => 2,
      "source" => %{
        "platform" => "github",
        "repo" => "acme/docs",
        "branch" => "main",
        "contentRoot" => "docs",
        "revision" => String.duplicate("a", 40)
      },
      "parserVersion" => "github-v1",
      "codecVersion" => "plate-v1",
      "collections" => [collection],
      "contents" => contents,
      "assets" => [],
      "diagnostics" => []
    }
  end

  def receipt(key, dataset) do
    bytes = Jason.encode!(dataset)
    digest = Datasets.digest(bytes)
    revision = dataset["source"]["revision"]
    ref = "import/previews/#{key.instance_id}/dataset/manifest.json"
    message = Jason.encode!([key.instance_id, ref, digest, revision])
    secret = System.fetch_env!("IMPORT_COMPLETION_SECRET")
    proof = :crypto.mac(:hmac, :sha256, secret, message) |> Base.encode16(case: :lower)

    Map.merge(key, %{
      manifest: bytes,
      dataset_ref: ref,
      dataset_digest: digest,
      source_revision: revision,
      completion_proof: proof
    })
  end

  def review(site, actor, dataset \\ dataset()) do
    input = start(site, actor) |> claim() |> receipt(dataset)
    assert {:ok, %{status: :reviewing} = job} = CMS.complete_doc_import(principal(), input)
    job
  end

  def target(site, key \\ "desktop") do
    %{
      target_key: key,
      source_collection_keys: ["manual"],
      existing_collection_id: site.docs_collection_id
    }
  end

  def selection(job, targets, decisions \\ []) do
    %{plan_revision: job.plan_revision, targets: targets, decisions: decisions}
  end

  def select(site, actor, job, targets, decisions \\ []) do
    input = selection(job, targets, decisions)
    assert {:ok, selected} = CMS.select_doc_import_targets(site, job.job_id, actor, input)
    selected
  end

  def frozen(job) do
    input = %{job_id: job.job_id, plan_revision: job.plan_revision}
    assert {:ok, plan} = CMS.doc_import_plan(principal(), input)
    plan
  end
end
