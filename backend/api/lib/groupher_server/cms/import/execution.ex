defmodule GroupherServer.CMS.Import.Execution do
  @moduledoc """
  冻结预览及独立单元的派发。所有写入由调用方持有 Job 锁并统一提交。

      确认计划 -> 初始化暂存条目 -> 分单元派发 -> 仅重试失败单元
  """

  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Import.{Confirmation, Datasets, Dispatch, Jobs, Plans}
  alias CMS.Import.Model.Job.{Attempt, Item}

  def preview(job, revision) do
    Dispatch.preview(%{job_id: job.hash_id, plan_revision: revision})
  end

  def start(job, plan, command, digest) do
    with true <- Repo.in_transaction?(),
         {:ok, {dataset, []}} <- Datasets.read(job),
         {:ok, progress} <- initialize(job, plan, dataset),
         {:ok, _} <- dispatch(job, command, Enum.map(plan["units"], &{&1["unitId"], 1})) do
      result =
        Map.put(job.result, "confirmation", %{"commandId" => command, "planDigest" => digest})

      Jobs.update(job, %{
        status: :processing,
        result: result,
        progress: progress,
        retryable: false
      })
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :import_job_not_ready}
    end
  end

  def retry(job, community, actor, command) do
    with true <- Repo.in_transaction?() and is_binary(command) and byte_size(command) == 36,
         {:ok, ^command} <- Ecto.UUID.cast(command),
         {:ok, {plan, digest}} <- Plans.frozen(job),
         %{"planDigest" => ^digest, "commandId" => original} <- job.result["confirmation"],
         false <- command in [original, job.command_id] do
      case Repo.all(from(a in Attempt, where: a.job_id == ^job.id and a.command_id == ^command)) do
        [] ->
          retry_failed(job, community, actor, command, plan, digest)

        [%Attempt{phase: "apply", plan_revision: revision} | _]
        when revision == job.plan_revision ->
          {:ok, job}

        _ ->
          {:error, :import_intent_conflict}
      end
    else
      true -> {:error, :import_intent_conflict}
      {:error, reason} -> {:error, reason}
      _ -> {:error, :import_job_not_ready}
    end
  end

  defp retry_failed(job, community, actor, command, plan, digest) do
    latest =
      Repo.all(
        from(a in Attempt,
          where:
            a.job_id == ^job.id and a.plan_revision == ^job.plan_revision and a.phase == "apply",
          distinct: a.unit_id,
          order_by: [asc: a.unit_id, desc: a.attempt]
        )
      )

    failed = for %{status: :failed} = row <- latest, do: {row.unit_id, row.attempt + 1}
    ids = MapSet.new(failed, &elem(&1, 0))
    units = Enum.filter(plan["units"], &MapSet.member?(ids, &1["unitId"]))

    with true <- Jobs.status(job) == :failed and job.retryable and failed != [],
         true <- length(units) == length(failed),
         {:ok, :pass} <- Confirmation.recheck(job, community, actor, plan, digest, units),
         {:ok, _} <- dispatch(job, command, failed) do
      failures = Map.drop(job.result["unitFailures"] || %{}, MapSet.to_list(ids))
      result = Map.put(job.result, "unitFailures", failures)
      Jobs.update(job, %{status: :processing, error_code: nil, retryable: false, result: result})
    else
      false -> {:error, :import_job_not_ready}
      {:error, reason} -> {:error, reason}
    end
  end

  defp dispatch(job, command, units) do
    Enum.reduce_while(units, {:ok, :pass}, fn {unit, number}, _ ->
      key = %{
        job_id: job.hash_id,
        phase: "apply",
        attempt: number,
        plan_revision: job.plan_revision,
        unit_id: unit
      }

      instance = Dispatch.instance_id(key)
      attrs = %{key | job_id: job.id} |> Map.merge(%{command_id: command, instance_id: instance})

      with {:ok, _} <- Repo.insert(Attempt.changeset(%Attempt{}, attrs)),
           {:ok, _} <- Dispatch.publish(key) do
        {:cont, {:ok, :pass}}
      else
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp initialize(job, plan, dataset) do
    sources = Map.new(dataset["contents"], &{&1["contentKey"], &1["sourceDigest"]})

    targets =
      for unit <- plan["units"], key <- unit["targetKeys"], into: %{} do
        {key, unit["unitId"]}
      end

    keys =
      for op <- plan["operations"],
          op["contentDecision"] in ["create", "update"],
          op["decision"] != "skip",
          uniq: true do
        {targets[op["targetKey"]], op["contentKey"]}
      end

    now = DateTime.utc_now(:second)

    rows =
      for {unit, key} <- keys do
        %{
          job_id: job.id,
          plan_revision: job.plan_revision,
          unit_id: unit,
          content_key: key,
          source_digest: sources[key],
          content_status: :pending,
          inserted_at: now,
          updated_at: now
        }
      end

    if Enum.all?(rows, &(is_binary(&1.unit_id) and is_binary(&1.source_digest))) do
      {count, _} = Repo.insert_all(Item, rows)
      totals = Enum.frequencies_by(keys, &elem(&1, 0))

      units =
        Map.new(plan["units"], fn unit ->
          id = unit["unitId"]
          {id, counts(Map.get(totals, id, 0))}
        end)

      {:ok, Map.merge(job.progress, %{"units" => units, "bodies" => counts(count)})}
    else
      {:error, :import_intent_conflict}
    end
  end

  defp counts(n), do: %{"total" => n, "pending" => n, "ready" => 0, "failed" => 0, "skipped" => 0}
end
