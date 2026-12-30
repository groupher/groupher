defmodule GroupherServer.CMS.Import.Units do
  @moduledoc """
  单元的锁内准入、回执恢复及提交收尾。调用方拥有事务。

      服务身份及执行键 -> 锁定尝试 -> 重放回执或提交新单元
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, Repo}

  alias CMS.Import.{
    Confirmation,
    Datasets,
    Jobs,
    Mappings,
    Plans,
    References,
    ServicePrincipal,
    Transaction
  }

  alias CMS.Import.Model.{Connection, Job}
  alias CMS.Import.Model.Job.{Attempt, Body, Item, Target}
  alias CMS.Model.Community

  def callback(principal, input, operation) do
    with {:ok, principal} <- ServicePrincipal.authorize_import(principal) do
      transition(input, fn job, attempt, digest, _context ->
        failure = get_in(job.result, ["unitFailures", attempt.unit_id])

        if Attempt.due?(attempt) or failure["errorCode"] == "import_execution_timeout" do
          {:error, :import_attempt_stale}
        else
          advance(job, attempt, principal.subject, operation, input, digest)
        end
      end)
    end
  end

  def exhaust(input, code) do
    transition(input, fn job, attempt, _digest, {site, actor, plan} ->
      case attempt.status do
        state when state in [:pending, :claimed] ->
          if Attempt.due?(attempt) do
            unit = Enum.find(plan["units"], &(&1["unitId"] == attempt.unit_id))

            with true <- is_nil(get_in(job.result, ["unitReceipts", attempt.unit_id])),
                 {:ok, :pass} <- Confirmation.authorize_timeout(job, site, actor, unit),
                 {:ok, :pass} <- validate_timeout(job, attempt) do
              fail(job, attempt, "import_execution_timeout", true)
            else
              false -> {:error, :import_attempt_stale}
              {:error, _} = error -> error
            end
          else
            if code == "import_execution_timeout" do
              {:error, :import_attempt_stale}
            else
              fail(job, attempt, code, true)
            end
          end

        :failed ->
          repeat_failure(job, attempt, code, true)

        _ ->
          {:error, :import_attempt_stale}
      end
    end)
  end

  defp validate_timeout(job, attempt) do
    if Jobs.status(job) == :processing and Attempt.due?(attempt) do
      {:ok, :pass}
    else
      {:error, :import_attempt_stale}
    end
  end

  defp transition(input, operation) do
    Transaction.run(fn ->
      with %Job{} = job <- Repo.get_by(Job, hash_id: input.job_id),
           %Accounts.Model.User{} = actor <- Repo.get(Accounts.Model.User, job.actor_id),
           {:ok, site} <- Jobs.admit(%Community{id: job.community_id}, actor),
           {:ok, job} <- Jobs.lock_owned(job.community_id, actor.id, input.job_id),
           {:ok, :pass} <- check_connection(job),
           {:ok, {plan, digest}} <- Plans.frozen(job),
           true <-
             plan["conflicts"] == [] and
               Enum.any?(plan["units"], &(&1["unitId"] == input.unit_id)),
           true <-
             job.plan_revision == input.plan_revision and job.status in [:processing, :failed],
           true <- DateTime.compare(job.expires_at, DateTime.utc_now()) == :gt,
           {:ok, attempt} <- current_attempt(job, input),
           {:ok, result} <- operation.(job, attempt, digest, {site, actor, plan}) do
        result
      else
        nil -> Repo.rollback(:import_job_not_found)
        false -> Repo.rollback(:import_attempt_stale)
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  defp advance(job, %Attempt{status: :pending} = attempt, subject, :claim, _, digest)
       when job.status == :processing do
    with {:ok, _} <-
           Repo.update(Attempt.changeset(attempt, %{status: :claimed, subject: subject})) do
      credentials(job, attempt, digest)
    end
  end

  defp advance(_, %Attempt{subject: subject}, caller, _, _, _) when subject != caller do
    {:error, :import_attempt_stale}
  end

  defp advance(job, %Attempt{status: :claimed} = attempt, _, :claim, _, digest)
       when job.status == :processing do
    credentials(job, attempt, digest)
  end

  defp advance(job, %Attempt{status: :claimed} = attempt, _, :fail, input, _)
       when job.status == :processing do
    fail(job, attempt, input.error_code, input.retryable)
  end

  defp advance(job, %Attempt{status: :failed} = attempt, _, :fail, input, _) do
    repeat_failure(job, attempt, input.error_code, input.retryable)
  end

  defp advance(_, _, _, _, _, _), do: {:error, :import_attempt_stale}

  defp fail(job, attempt, code, retryable) do
    failure = %{"attempt" => attempt.attempt, "errorCode" => code, "retryable" => retryable}
    failures = Map.put(job.result["unitFailures"] || %{}, attempt.unit_id, failure)

    with {:ok, _} <- Repo.update(Attempt.changeset(attempt, %{status: :failed})),
         {:ok, updated} <- refresh(job, Map.put(job.result, "unitFailures", failures)) do
      {:ok, Jobs.project(updated)}
    end
  end

  defp repeat_failure(job, attempt, code, retryable) do
    case get_in(job.result, ["unitFailures", attempt.unit_id]) do
      %{"errorCode" => ^code, "retryable" => ^retryable} -> {:ok, Jobs.project(job)}
      _ -> {:error, :import_intent_conflict}
    end
  end

  defp credentials(job, attempt, digest) do
    with {:ok, references} <- References.resolve(job, attempt) do
      {:ok,
       %{
         claimed: true,
         expires_at: Attempt.deadline(attempt, job),
         plan_digest: digest,
         dataset_digest: job.dataset_digest,
         dataset_ref: job.dataset_ref,
         references: references
       }}
    end
  end

  def lock(principal, input) do
    with true <- Repo.in_transaction?(),
         {:ok, principal} <- ServicePrincipal.authorize_import(principal),
         %Job{} = job <- Repo.get_by(Job, hash_id: input.job_id),
         %Accounts.Model.User{} = actor <- Repo.get(Accounts.Model.User, job.actor_id),
         {:ok, community} <- Jobs.admit(%Community{id: job.community_id}, actor),
         {:ok, job} <- Jobs.lock_owned(job.community_id, actor.id, input.job_id),
         {:ok, :pass} <- check_connection(job),
         {:ok, {plan, digest}} <- Plans.frozen(job),
         {:ok, attempt} <- attempt(job, input, principal.subject),
         {:ok, :pass} <- validate(job, input, digest, attempt) do
      if attempt.status == :completed do
        with {:ok, :pass} <- Plans.authorize(job, community, actor, plan) do
          replay(job, attempt)
        end
      else
        locked(job, actor, community, attempt, plan)
      end
    else
      nil -> {:error, :import_job_not_found}
      false -> {:error, :transaction_required}
      {:error, _} = error -> error
    end
  end

  defp check_connection(job) do
    query =
      from(c in Connection,
        where:
          c.id == ^job.connection_id and c.community_id == ^job.community_id and
            c.status == :active,
        lock: "FOR SHARE",
        select: c.id
      )

    if Repo.one(query), do: {:ok, :pass}, else: {:error, :import_forbidden}
  end

  defp attempt(job, key, subject) do
    with {:ok, current} <- current_attempt(job, key),
         true <- current.subject == subject and current.status in [:claimed, :completed] do
      {:ok, current}
    else
      false -> {:error, :import_attempt_stale}
      error -> error
    end
  end

  defp current_attempt(job, key) do
    current =
      Repo.one(
        from(a in Attempt,
          where:
            a.job_id == ^job.id and a.phase == "apply" and
              a.plan_revision == ^key.plan_revision and a.unit_id == ^key.unit_id,
          order_by: [desc: a.attempt],
          limit: 1,
          lock: "FOR UPDATE"
        )
      )

    cond do
      job.plan_revision != key.plan_revision or key.phase != "apply" ->
        {:error, :import_attempt_stale}

      is_nil(current) or key.attempt > current.attempt ->
        {:error, :import_attempt_unknown}

      current.attempt != key.attempt or current.instance_id != key.instance_id ->
        {:error, :import_attempt_stale}

      true ->
        {:ok, current}
    end
  end

  defp validate(job, input, digest, attempt) do
    cond do
      input.dataset_digest != job.dataset_digest or input.plan_digest != digest ->
        {:error, :import_intent_conflict}

      attempt.status == :completed ->
        {:ok, :pass}

      Attempt.due?(attempt) or job.status in [:cancelled, :expired] or
          DateTime.compare(job.expires_at, DateTime.utc_now()) != :gt ->
        {:error, :import_attempt_stale}

      job.status not in [:processing, :applying] ->
        {:error, :import_job_not_ready}

      true ->
        {:ok, :pass}
    end
  end

  defp replay(job, attempt) do
    case get_in(job.result, ["unitReceipts", attempt.unit_id]) do
      %{"attempt" => number, "planRevision" => revision} = receipt
      when number == attempt.attempt and revision == job.plan_revision ->
        {:ok, {:replay, receipt}}

      _ ->
        {:error, :import_intent_conflict}
    end
  end

  defp locked(job, actor, community, attempt, plan) do
    with [] <- plan["conflicts"],
         %{"targetKeys" => keys} = unit <-
           Enum.find(plan["units"], &(&1["unitId"] == attempt.unit_id)),
         {:ok, {dataset, _}} <- Datasets.read(job) do
      targets =
        Repo.all(
          from(t in Target,
            where:
              t.job_id == ^job.id and t.plan_revision == ^job.plan_revision and
                t.target_key in ^keys,
            order_by: t.target_key,
            lock: "FOR UPDATE"
          )
        )

      if length(targets) == length(keys) do
        {:ok,
         %{
           job: job,
           actor: actor,
           community: community,
           attempt: attempt,
           dataset: dataset,
           plan: plan,
           unit: unit,
           targets: targets
         }}
      else
        {:error, :import_intent_conflict}
      end
    else
      {:error, _} = error -> error
      _ -> {:error, :import_intent_conflict}
    end
  end

  def finish(%{job: job, attempt: attempt, unit: unit, plan: plan, targets: targets}, receipt) do
    with true <- Repo.in_transaction?() and attempt.status == :claimed,
         {:ok, :pass} <- validate_deadline(job, attempt),
         {:ok, :pass} <- bind_targets(targets, receipt["collections"]),
         {:ok, :pass} <- Mappings.retain_unit(job, unit, plan, targets),
         {:ok, _} <- Repo.update(Attempt.changeset(attempt, %{status: :completed})),
         {:ok, _} <- save_result(job, plan, unit, receipt) do
      items =
        from(i in Item,
          where:
            i.job_id == ^job.id and i.plan_revision == ^job.plan_revision and
              i.unit_id == ^attempt.unit_id,
          select: i.id
        )

      Repo.delete_all(
        from(b in Body, where: b.job_id == ^job.id and b.job_item_id in subquery(items))
      )

      {:ok, receipt}
    else
      false -> {:error, :import_attempt_stale}
      {:error, _} = error -> error
    end
  end

  @doc "等待条目锁或写入锁后，按当前时间复核执行权。"
  def validate_deadline(job, attempt) do
    if Attempt.due?(attempt) or DateTime.compare(job.expires_at, DateTime.utc_now()) != :gt do
      {:error, :import_attempt_stale}
    else
      {:ok, :pass}
    end
  end

  defp bind_targets(targets, collections)
       when is_map(collections) and map_size(collections) == length(targets) do
    Enum.reduce_while(targets, {:ok, :pass}, fn target, _ ->
      case collections[target.target_key] do
        %{"collectionId" => id} when is_binary(id) and id == target.collection_id ->
          case bind_target(target) do
            {:ok, :pass} -> {:cont, {:ok, :pass}}
            error -> {:halt, error}
          end

        _ ->
          {:halt, {:error, :import_intent_conflict}}
      end
    end)
  end

  defp bind_targets(_, _), do: {:error, :import_intent_conflict}

  defp bind_target(%Target{new_collection_spec: nil}), do: {:ok, :pass}

  defp bind_target(target) do
    # Locks.resolve 已在内存中绑定集合，必须把同值字段与规格清空一起写入。
    changes =
      target
      |> Target.changeset(%{new_collection_spec: nil})
      |> Ecto.Changeset.force_change(:collection_id, target.collection_id)

    case Repo.update(changes) do
      {:ok, _} -> {:ok, :pass}
      {:error, _} -> {:error, :import_intent_conflict}
    end
  end

  defp save_result(job, _plan, unit, receipt) do
    receipts = Map.put(job.result["unitReceipts"] || %{}, unit["unitId"], receipt)
    completed = (job.result["completedUnits"] || []) ++ [unit]
    result = Map.merge(job.result, %{"unitReceipts" => receipts, "completedUnits" => completed})
    refresh(job, result)
  end

  defp refresh(job, result) do
    latest =
      Repo.all(
        from(a in Attempt,
          where:
            a.job_id == ^job.id and a.phase == "apply" and a.plan_revision == ^job.plan_revision,
          distinct: a.unit_id,
          order_by: [asc: a.unit_id, desc: a.attempt]
        )
      )

    failed = Enum.filter(latest, &(&1.status == :failed))

    attrs =
      cond do
        Enum.any?(latest, &(&1.status in [:pending, :claimed])) ->
          %{status: :processing, result: result}

        failed == [] and latest != [] ->
          %{status: :completed, completed_at: DateTime.utc_now(:second), result: result}

        failed != [] ->
          failures = Enum.map(failed, &result["unitFailures"][&1.unit_id])

          %{
            status: :failed,
            retryable: Enum.all?(failures, & &1["retryable"]),
            error_code: hd(failures)["errorCode"],
            result: result
          }

        true ->
          %{
            status: :failed,
            retryable: false,
            error_code: "import_attempt_unknown",
            result: result
          }
      end

    Jobs.update(job, attrs)
  end
end
