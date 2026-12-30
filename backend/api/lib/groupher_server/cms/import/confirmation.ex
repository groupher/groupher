defmodule GroupherServer.CMS.Import.Confirmation do
  @moduledoc """
  在 Job 锁内复核冻结决定及受众，确认回执与单元调度同事务保存。

      计划版本与决定 -> 锁内核对目标、正文和受众 -> 登记单元尝试
  """

  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Articles.MutationLock
  alias CMS.Import.{Bindings, Execution, Jobs, Mappings, Plans, Targets, Transaction}
  alias CMS.Import.Model.Connection
  alias CMS.Import.Model.Job.{Attempt, Target}
  alias CMS.Model.{DocsCollection, DocsPublishQueue}

  def confirm(community, id, actor, input) do
    Transaction.run(fn ->
      with {:ok, canonical} <- Jobs.admit(community, actor),
           {:ok, job} <- Jobs.lock_owned(canonical.id, actor.id, id),
           {:ok, command, revision, decisions} <- intent(input),
           true <- revision == job.plan_revision,
           {:ok, {plan, digest}} <- Plans.frozen(job),
           true <- decisions == plan["decisions"],
           {:ok, updated} <- confirm_locked(job, canonical, actor, command, plan, digest),
           {:ok, :pass} <- Plans.authorize(updated, canonical, actor) do
        Jobs.project(updated)
      else
        false -> Repo.rollback(:import_intent_conflict)
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  defp intent(%{command_id: command, plan_revision: revision, decisions: rows} = input)
       when map_size(input) == 3 and is_binary(command) and byte_size(command) == 36 and
              is_integer(revision) and revision > 0 and is_list(rows) and length(rows) <= 300 do
    with {:ok, ^command} <- Ecto.UUID.cast(command),
         true <- Enum.all?(rows, &Targets.decision?/1) do
      decisions =
        rows
        |> Enum.sort_by(&{&1.target_key, &1.content_key})
        |> Enum.map(fn row ->
          %{
            "targetKey" => row.target_key,
            "contentKey" => row.content_key,
            "action" => row.action
          }
        end)

      {:ok, command, revision, decisions}
    else
      _ -> {:error, :import_input_invalid}
    end
  end

  defp intent(_), do: {:error, :import_input_invalid}

  defp confirm_locked(job, community, actor, command, plan, digest) do
    case job.result["confirmation"] do
      %{"commandId" => ^command, "planDigest" => ^digest} ->
        {:ok, job}

      nil ->
        with true <-
               Jobs.status(job) == :reviewing and plan["conflicts"] == [] and plan["units"] != [],
             false <-
               command == job.command_id or
                 Repo.exists?(
                   from(a in Attempt,
                     where: a.job_id == ^job.id and a.command_id == ^command
                   )
                 ),
             {:ok, :pass} <- recheck(job, community, actor, plan, digest, plan["units"]) do
          Execution.start(job, plan, command, digest)
        else
          false -> {:error, :import_job_not_ready}
          true -> {:error, :import_intent_conflict}
          {:error, reason} -> {:error, reason}
        end

      _ ->
        {:error, :import_intent_conflict}
    end
  end

  def recheck(job, community, actor, plan, digest, units) do
    keys = MapSet.new(Enum.flat_map(units, & &1["targetKeys"]))
    targets = Mappings.reference_targets(job, plan)

    with %Connection{status: :active} <-
           Repo.get_by(Connection, id: job.connection_id, community_id: community.id),
         {:ok, _} <- Jobs.admit(community, actor),
         {:ok, :pass} <- check_targets(job, community, actor, keys),
         {:ok, {%{"bindings" => bindings}, ^digest}} <- Plans.snapshot(job),
         expected = Enum.filter(bindings, &MapSet.member?(keys, &1["targetKey"])),
         {:ok, :pass} <- lock_articles(community, expected),
         {:ok, current} <- Bindings.read(job, community, actor, targets),
         true <- Enum.filter(current, &MapSet.member?(keys, &1["targetKey"])) == expected do
      {:ok, :pass}
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :import_intent_conflict}
    end
  end

  defp lock_articles(community, bindings) do
    ids =
      bindings
      |> Enum.map(& &1["articleId"])
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()
      |> Enum.sort()

    case ids do
      [] -> {:ok, :pass}
      _ -> MutationLock.admit(ids, [community.id], :exclusive)
    end
  end

  @doc "超时只封存尝试。核对当前授权，不要求目录版本、正文基线或受众与旧计划一致。"
  def authorize_timeout(job, community, actor, unit) do
    keys = MapSet.new(unit["targetKeys"])
    targets = lock_targets(job, community, keys)
    ids = for target <- targets, target.collection_id, do: target.collection_id

    active =
      Repo.all(
        from(c in DocsCollection,
          where: c.community_id == ^community.id and c.id in ^ids and is_nil(c.archived_at),
          order_by: c.id,
          lock: "FOR UPDATE",
          select: c.id
        )
      )

    with true <- length(targets) == MapSet.size(keys),
         {:ok, :pass} <- authorize_creation(community, actor, targets),
         {:ok, _} <- Bindings.source_facts(job, community, actor, active) do
      {:ok, :pass}
    else
      false -> {:error, :import_intent_conflict}
      {:error, _} = error -> error
    end
  end

  defp authorize_creation(community, actor, targets) do
    if Enum.any?(targets, & &1.new_collection_spec) do
      case CMS.Gate.check_community_workflow_in_transaction(
             actor,
             :docs_queue_configure,
             community
           ) do
        {:ok, _} -> {:ok, :pass}
        {:error, _} -> {:error, :import_forbidden}
      end
    else
      {:ok, :pass}
    end
  end

  defp lock_targets(job, community, keys) do
    target_keys = MapSet.to_list(keys)

    Repo.all(
      from(t in Target,
        where:
          t.job_id == ^job.id and t.plan_revision == ^job.plan_revision and
            t.community_id == ^community.id and t.target_key in ^target_keys,
        order_by: t.target_key,
        lock: "FOR UPDATE"
      )
    )
  end

  defp check_targets(job, community, actor, keys) do
    targets = lock_targets(job, community, keys)
    ids = for target <- targets, target.collection_id, do: target.collection_id

    slugs =
      for target <- targets, target.new_collection_spec, do: target.new_collection_spec["slug"]

    collections =
      Repo.all(
        from(c in DocsCollection,
          where: c.community_id == ^community.id and (c.id in ^ids or c.slug in ^slugs),
          order_by: c.id,
          lock: "FOR UPDATE",
          select: {c.id, c.archived_at}
        )
      )

    revisions =
      Repo.all(
        from(q in DocsPublishQueue,
          where: q.community_id == ^community.id and q.collection_id in ^ids,
          order_by: q.collection_id,
          lock: "FOR UPDATE",
          select: {q.collection_id, q.tree_lock_version}
        )
      )
      |> Map.new()

    valid =
      Enum.all?(targets, fn target ->
        id = target.collection_id
        is_nil(id) or target.target_revision == to_string(Map.get(revisions, id, 0))
      end)

    cond do
      length(targets) != MapSet.size(keys) or not valid ->
        {:error, :import_intent_conflict}

      MapSet.new(collections) != MapSet.new(ids, &{&1, nil}) ->
        {:error, :import_intent_conflict}

      true ->
        authorize_creation(community, actor, targets)
    end
  end
end
