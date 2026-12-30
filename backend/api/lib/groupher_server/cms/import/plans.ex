defmodule GroupherServer.CMS.Import.Plans do
  @moduledoc """
  Phoenix 冻结计划版本，用户和 Worker 只读取同一份结果。

      目标与决定 -> 读取映射事实 -> 冻结计划和摘要 -> 用户及服务读取
  """

  alias GroupherServer.{Accounts, CMS, Repo}

  alias CMS.Import.{
    Bindings,
    Datasets,
    Diagnostics,
    Execution,
    Jobs,
    MappingReviews,
    Planning,
    Targets,
    Transaction
  }

  alias CMS.Import.Model.{Job, Plan}
  alias CMS.Import.Model.Job.Attempt
  alias CMS.Model.Community

  def save(job, community, actor, input, revision) do
    targets = Enum.map(input.targets, &Targets.external/1)
    completed = Enum.map(Targets.completed(job), &Targets.external/1)

    decisions =
      Enum.map(input.decisions, fn d ->
        %{"targetKey" => d.target_key, "contentKey" => d.content_key, "action" => d.action}
      end)

    with {:ok, {manifest, blockers}} <- Datasets.read(job),
         {:ok, bindings} <- Bindings.read(job, community, actor, targets ++ completed),
         {:ok, plan} <-
           Planning.build(%{
             "dataset" => manifest,
             "targets" => targets,
             "decisions" => decisions,
             "bindings" => bindings,
             "completedUnits" => job.result["completedUnits"] || []
           }),
         {:ok, :pass} <- verify_confirmations(job, plan, bindings) do
      conflicts =
        MappingReviews.conflicts(job, targets, plan["units"]) ++
          Diagnostics.conflicts(manifest, blockers, plan)

      warnings = Diagnostics.warnings(manifest, plan)

      plan =
        plan
        |> Map.put("warnings", warnings)
        |> Map.update!("conflicts", &(conflicts ++ &1))
        |> reserve_identities()

      payload =
        Jason.encode!(%{
          "jobId" => job.hash_id,
          "planRevision" => revision,
          "datasetDigest" => job.dataset_digest,
          "plan" => plan,
          "bindings" => bindings
        })

      with {:ok, saved} <-
             Repo.insert(%Plan{
               job_id: job.id,
               plan_revision: revision,
               payload: payload,
               digest: Datasets.digest(payload)
             }),
           {:ok, _} <- Execution.preview(job, revision) do
        {:ok, saved}
      end
    end
  end

  # 只接受上一版冻结操作中已经展示的唯一映射。不得用新目标、变更后的绑定或新任务复用确认。
  defp verify_confirmations(job, plan, bindings) do
    decisions =
      Enum.filter(plan["decisions"], &(&1["action"] in Planning.Input.mapping_actions()))

    case decisions do
      [] ->
        {:ok, :pass}

      _ when job.plan_revision == 0 ->
        {:error, :import_intent_conflict}

      _ ->
        with {:ok, {previous, _}} <- snapshot(job) do
          if Enum.all?(decisions, &confirmed?(&1, previous, plan, bindings)) do
            {:ok, :pass}
          else
            {:error, :import_intent_conflict}
          end
        end
    end
  end

  defp confirmed?(decision, previous, plan, bindings) do
    target = decision["targetKey"]
    content = decision["contentKey"]
    prior = previous["plan"]

    operation = fn row ->
      row["targetKey"] == target and row["contentKey"] == content and row["nodeType"] == "page"
    end

    selected = fn row -> row["targetKey"] == target end
    mapped = fn row -> row["targetKey"] == target and row["contentKey"] == content end

    with [%{"mappingConfirmation" => true} = old] <- Enum.filter(prior["operations"], operation),
         [%{"mappingConfirmation" => true} = new] <- Enum.filter(plan["operations"], operation),
         [%{"existingCollectionId" => id} = destination] <-
           Enum.filter(prior["targets"], selected),
         true <- is_binary(id) and [destination] == Enum.filter(plan["targets"], selected),
         [%{"authorized" => true} = binding] <- Enum.filter(previous["bindings"], mapped),
         true <- [binding] == Enum.filter(bindings, mapped),
         keys = ~w(sourceCollectionKey nodeKey contentKey treeNodeId articleId),
         true <- Map.take(old, keys) == Map.take(binding, keys),
         true <- Map.take(new, keys) == Map.take(binding, keys) do
      allowed_action?(decision["action"], old, prior)
    else
      _ -> false
    end
  end

  defp allowed_action?("confirmMapping", _, _), do: true

  defp allowed_action?(action, operation, prior) do
    previous =
      Enum.find(prior["decisions"], fn row ->
        row["targetKey"] == operation["targetKey"] and
          row["contentKey"] == operation["contentKey"]
      end)

    previous["action"] == action or
      (previous["action"] == "confirmMapping" and conflict_at?(prior["conflicts"], operation))
  end

  defp conflict_at?(conflicts, operation) do
    keys = ~w(targetKey sourceCollectionKey nodeKey contentKey)

    Enum.any?(conflicts, fn issue ->
      issue["code"] in ~w(divergentChanges sharedAudience retainedChanged) and
        Map.take(issue, keys) == Map.take(operation, keys)
    end)
  end

  defp reserve_identities(plan) do
    pages = Enum.filter(plan["operations"], &(&1["nodeType"] == "page" and &1["contentIdentity"]))

    ids =
      pages
      |> Enum.group_by(& &1["contentIdentity"])
      |> Map.new(fn {identity, rows} ->
        existing = Enum.find_value(rows, & &1["articleId"])
        {identity, existing || Ecto.UUID.generate()}
      end)

    operations =
      Enum.map(plan["operations"], fn row ->
        row
        |> Map.put("plannedNodeId", row["treeNodeId"] || Ecto.UUID.generate())
        |> Map.put("plannedArticleId", ids[row["contentIdentity"]])
      end)

    Map.put(plan, "operations", operations)
  end

  def source_collections(%Job{dataset_digest: nil}), do: []

  def source_collections(job) do
    case Datasets.read(job) do
      {:ok, {%{"collections" => collections}, _}} when is_list(collections) ->
        Enum.map(collections, &Map.take(&1, ~w(sourceCollectionKey title slug)))

      _ ->
        []
    end
  end

  def authorize(%Job{plan_revision: 0}, _, _), do: {:ok, :pass}

  def authorize(job, site, actor) do
    with {:ok, {plan, _}} <- frozen(job) do
      authorize(job, site, actor, plan)
    end
  end

  def authorize(job, site, actor, plan) do
    current =
      Enum.map(Targets.project(job), fn target ->
        %{
          "targetKey" => target.target_key,
          "existingCollectionId" => target.existing_collection_id,
          "sourceCollectionKeys" => target.source_collection_keys
        }
      end)

    completed = Enum.map(Targets.completed(job), &Targets.external/1)

    with {:ok, bindings} <- Bindings.read(job, site, actor, current ++ completed) do
      visible = MapSet.new(bindings, & &1["articleId"])

      if Enum.all?(plan["operations"], fn row ->
           is_nil(row["articleId"]) or MapSet.member?(visible, row["articleId"])
         end) do
        {:ok, :pass}
      else
        {:error, :import_forbidden}
      end
    end
  end

  def project(%Job{plan_revision: 0}), do: nil

  def project(job) do
    case frozen(job) do
      {:ok, {plan, _}} -> public_plan(plan)
      _ -> nil
    end
  end

  defp public_plan(plan) do
    operations =
      Enum.map(plan["operations"], fn row ->
        public = Map.drop(row, ~w(plannedNodeId plannedArticleId retained))

        case row["retained"] do
          nil ->
            public

          retained ->
            Map.put(
              public,
              "retained",
              Map.take(retained, ~w(contentDecision navigationDecision))
            )
        end
      end)

    Map.put(plan, "operations", operations)
  end

  def read(principal, id, revision) do
    Transaction.run(fn ->
      with %Job{} = job <- Repo.get_by(Job, hash_id: id),
           %Accounts.Model.User{} = actor <- Repo.get(Accounts.Model.User, job.actor_id),
           {:ok, site} <- Jobs.admit(%Community{id: job.community_id}, actor),
           {:ok, current} <- Jobs.lock_owned(job.community_id, actor.id, id),
           true <-
             current.plan_revision == revision and
               Jobs.status(current) in [:reviewing, :processing, :applying],
           %Attempt{} <-
             Repo.get_by(Attempt,
               job_id: job.id,
               phase: "analyze",
               subject: principal.subject,
               status: :completed
             ),
           {:ok, {plan, digest}} <- frozen(current),
           {:ok, :pass} <- authorize(current, site, actor, plan),
           %Plan{payload: payload} <-
             Repo.get_by(Plan, job_id: current.id, plan_revision: revision) do
        %{
          plan: public_plan(plan),
          payload: payload,
          plan_digest: digest,
          dataset_ref: current.dataset_ref
        }
      else
        nil -> Repo.rollback(:import_job_not_found)
        false -> Repo.rollback(:import_attempt_stale)
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  def frozen(job) do
    with {:ok, {data, digest}} <- snapshot(job) do
      {:ok, {data["plan"], digest}}
    end
  end

  def snapshot(job) do
    with %Plan{} = row <- Repo.get_by(Plan, job_id: job.id, plan_revision: job.plan_revision),
         true <- row.digest == Datasets.digest(row.payload),
         {:ok, data} <- Jason.decode(row.payload),
         true <-
           data["jobId"] == job.hash_id and data["planRevision"] == job.plan_revision and
             data["datasetDigest"] == job.dataset_digest do
      {:ok, {data, row.digest}}
    else
      nil -> {:error, :import_job_not_ready}
      _ -> {:error, :import_proof_invalid}
    end
  end
end
