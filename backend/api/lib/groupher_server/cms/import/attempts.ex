defmodule GroupherServer.CMS.Import.Attempts do
  @moduledoc """
  分析尝试和调度事件在同一事务内登记。服务回调先核验任务、权限和尝试，再变更状态。

      任务及分析尝试 -> 调度事件 -> 领取与终态回调
  """

  require Logger
  import Ecto.Query

  alias GroupherServer.{Accounts, CMS, Repo}
  alias CMS.Import.{Datasets, Dispatch, Jobs, Transaction}
  alias CMS.Import.Model.{Connection, Job}
  alias CMS.Import.Model.Job.Attempt
  alias CMS.Model.Community

  @key [:job_id, :phase, :attempt, :instance_id]

  def dispatch(job, number, command_id) do
    payload = %{
      job_id: job.hash_id,
      phase: "analyze",
      attempt: number,
      plan_revision: 0,
      unit_id: ""
    }

    attrs = %{
      job_id: job.id,
      phase: payload.phase,
      attempt: number,
      command_id: command_id,
      instance_id: instance_id(payload)
    }

    with {:ok, attempt} <- Repo.insert(Attempt.changeset(%Attempt{}, attrs)),
         {:ok, _} <- Dispatch.publish(payload) do
      {:ok, attempt}
    end
  end

  defp instance_id(key), do: "import-#{key.job_id}-#{key.phase}-#{key.attempt}"

  def validate(
        %{job_id: id, phase: "analyze", attempt: number, instance_id: instance} = input,
        operation
      )
      when is_binary(id) and byte_size(id) == 36 and is_integer(number) and
             number in 1..2_147_483_647 do
    with {:ok, job_id} <- Ecto.UUID.cast(id),
         true <- instance == instance_id(%{input | job_id: job_id}),
         true <- valid_payload?(input, operation) do
      {:ok, %{input | job_id: job_id}}
    else
      _ -> {:error, :import_input_invalid}
    end
  end

  def validate(%{phase: "apply"} = input, operation) when operation in [:claim, :fail] do
    fields = [:job_id, :phase, :attempt, :plan_revision, :unit_id]
    key = Map.take(input, fields)

    with true <- Dispatch.valid_payload?(key),
         true <- input[:instance_id] == "#{instance_id(key)}-#{key.plan_revision}-#{key.unit_id}",
         true <- valid_payload?(Map.drop(input, [:plan_revision, :unit_id]), operation) do
      {:ok, input}
    else
      _ -> {:error, :import_input_invalid}
    end
  end

  def validate(_, _), do: {:error, :import_input_invalid}

  defp valid_payload?(input, :claim), do: map_size(input) == length(@key)

  defp valid_payload?(input, :fail) do
    map_size(input) == length(@key) + 2 and is_boolean(input[:retryable]) and
      is_binary(input[:error_code]) and
      Regex.match?(~r/\A[a-z][a-z0-9_]{0,119}\z/, input.error_code)
  end

  defp valid_payload?(input, :complete) do
    map_size(input) == length(@key) + 5 and is_binary(input[:manifest]) and
      bounded?(input[:dataset_ref]) and
      bounded?(input[:source_revision]) and digest?(input[:dataset_digest]) and
      digest?(input[:completion_proof])
  end

  defp bounded?(value) do
    is_binary(value) and byte_size(value) in 1..255 and String.valid?(value) and
      not String.contains?(value, <<0>>)
  end

  defp digest?(value), do: is_binary(value) and Regex.match?(~r/\A[0-9a-f]{64}\z/, value)

  @doc "对账确认派发耗尽、原实例终止或执行到期后封存当前尝试。"
  def exhaust(
        %{job_id: id, phase: "analyze", attempt: number, plan_revision: 0, unit_id: ""} = key,
        code
      )
      when is_binary(id) and byte_size(id) == 36 and is_integer(number) and number > 0 and
             code in [
               "import_dispatch_unavailable",
               "import_workflow_failed",
               "import_execution_timeout"
             ] do
    Transaction.run(fn ->
      with {:ok, job} <- admit(id),
           {:ok, attempt} <- current_attempt(job, Map.put(key, :instance_id, instance_id(key))),
           true <-
             code != "import_execution_timeout" or
               (Attempt.due?(attempt) and is_nil(job.dataset_digest) and job.plan_revision == 0 and
                  is_nil(job.dataset_ref) and is_nil(job.source_revision)),
           {:ok, result} <- exhaust_current(job, attempt, code) do
        result
      else
        false -> Repo.rollback(:import_attempt_stale)
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  def exhaust(%{phase: "apply"} = key, code)
      when code in [
             "import_dispatch_unavailable",
             "import_workflow_failed",
             "import_execution_timeout"
           ] do
    if Dispatch.valid_payload?(key) do
      CMS.Import.Units.exhaust(Map.put(key, :instance_id, Dispatch.instance_id(key)), code)
    else
      {:error, :import_input_invalid}
    end
  end

  def exhaust(_, _), do: {:error, :import_input_invalid}

  defp exhaust_current(job, %Attempt{status: state} = attempt, code)
       when state in [:pending, :claimed] do
    finish(job, attempt, :failed, %{status: :failed, retryable: true, error_code: code})
  end

  defp exhaust_current(job, %Attempt{status: :failed}, code) when job.error_code == code do
    {:ok, Jobs.project(job)}
  end

  defp exhaust_current(_, _, _), do: {:error, :import_attempt_stale}

  def receive_callback(principal, %{phase: "apply"} = input, operation) do
    CMS.Import.Units.callback(principal, input, operation)
  end

  def receive_callback(principal, input, :complete) do
    # 归档读取在事务外完成。进入写事务后重新检查尝试、服务身份和权限。
    with {:ok, :pass} <- preflight(principal, input),
         {:ok, dataset} <- Datasets.prepare(input) do
      receive_callback(principal, Map.put(input, :dataset, dataset), :verified_complete)
    end
  end

  def receive_callback(principal, input, operation) do
    Transaction.run(fn ->
      with {:ok, job} <- admit(input.job_id),
           {:ok, attempt} <- current_attempt(job, input),
           {:ok, :pass} <- execution_allowed(job, attempt),
           {:ok, result} <- advance(job, attempt, principal.subject, input, operation) do
        result
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  defp preflight(principal, input) do
    Transaction.run(fn ->
      with {:ok, job} <- admit(input.job_id),
           {:ok, attempt} <- current_attempt(job, input),
           {:ok, :pass} <- execution_allowed(job, attempt),
           true <-
             attempt.subject == principal.subject and attempt.status in [:claimed, :completed] do
        :pass
      else
        {:error, reason} -> Repo.rollback(reason)
        _ -> Repo.rollback(:import_attempt_stale)
      end
    end)
  end

  defp execution_allowed(job, attempt) do
    if Attempt.due?(attempt) or
         (attempt.status == :failed and job.error_code == "import_execution_timeout") do
      {:error, :import_attempt_stale}
    else
      {:ok, :pass}
    end
  end

  defp admit(id) do
    with %Job{} = job <- Repo.get_by(Job, hash_id: id),
         %Accounts.Model.User{} = actor <- Repo.get(Accounts.Model.User, job.actor_id),
         {:ok, _} <- Jobs.admit(%Community{id: job.community_id}, actor),
         {:ok, locked} <- Jobs.lock_owned(job.community_id, actor.id, id),
         %Connection{status: :active} <-
           Repo.get_by(Connection, id: locked.connection_id, community_id: locked.community_id) do
      {:ok, locked}
    else
      nil -> {:error, :import_job_not_found}
      {:error, reason} -> {:error, reason}
      _ -> {:error, :import_forbidden}
    end
  end

  defp current_attempt(job, input) do
    latest =
      Repo.one(
        from(a in Attempt,
          where: a.job_id == ^job.id and a.phase == ^input.phase,
          order_by: [desc: a.attempt],
          limit: 1,
          lock: "FOR UPDATE"
        )
      )

    cond do
      is_nil(latest) or input.attempt > latest.attempt ->
        Logger.warning("未知导入尝试待核查", job_id: job.hash_id, attempt: input.attempt)
        {:error, :import_attempt_unknown}

      input.attempt != latest.attempt or input.instance_id != latest.instance_id ->
        {:error, :import_attempt_stale}

      Jobs.status(job) in [:cancelled, :expired] ->
        {:error, :import_attempt_stale}

      true ->
        {:ok, latest}
    end
  end

  defp advance(job, %Attempt{status: :pending} = attempt, subject, _, :claim) do
    with :analyzing <- Jobs.status(job),
         {:ok, _} <- write_attempt(attempt, %{status: :claimed, subject: subject}) do
      credentials(job, attempt)
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :import_attempt_stale}
    end
  end

  defp advance(_, %Attempt{subject: subject}, caller, _, _) when subject != caller do
    {:error, :import_attempt_stale}
  end

  defp advance(job, %Attempt{status: :claimed} = attempt, _, _, :claim) do
    credentials(job, attempt)
  end

  defp advance(job, %Attempt{status: status} = attempt, _, input, :verified_complete)
       when status in [:claimed, :completed] do
    attrs = Map.take(input, [:dataset_ref, :dataset_digest, :source_revision])
    complete(job, attempt, attrs, input.dataset)
  end

  defp advance(job, %Attempt{status: :failed}, _, input, :fail) do
    if job.error_code == input.error_code and job.retryable == input.retryable do
      {:ok, Jobs.project(job)}
    else
      {:error, :import_intent_conflict}
    end
  end

  defp advance(job, %Attempt{status: :claimed} = attempt, _, input, :fail) do
    finish(job, attempt, :failed, %{
      status: :failed,
      error_code: input.error_code,
      retryable: input.retryable
    })
  end

  defp advance(_, _, _, _, _), do: {:error, :import_attempt_stale}

  defp credentials(job, attempt) do
    source = job.source_info

    info =
      case source["platform"] do
        "github" ->
          %{
            platform: "github",
            repo: source["repo"],
            branch: source["branch"],
            content_root: source["content_root"]
          }

        "archive" ->
          %{
            platform: "archive",
            source_key: source["source_key"],
            artifact_ref: source["artifact_ref"],
            digest: source["digest"]
          }
      end

    {:ok, %{claimed: true, source: info, expires_at: Attempt.deadline(attempt, job)}}
  end

  defp complete(job, %Attempt{status: :completed}, attrs, _) do
    if Map.take(job, Map.keys(attrs)) == attrs do
      {:ok, Jobs.project(job)}
    else
      {:error, :import_intent_conflict}
    end
  end

  defp complete(job, attempt, attrs, dataset) do
    with {:ok, _} <- Datasets.save(job, dataset) do
      finish(job, attempt, :completed, Map.put(attrs, :status, :reviewing))
    end
  end

  defp finish(job, attempt, state, attrs) do
    with :analyzing <- Jobs.status(job),
         {:ok, _} <- write_attempt(attempt, %{status: state}),
         {:ok, updated} <- Jobs.update(job, attrs) do
      {:ok, Jobs.project(updated)}
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :import_attempt_stale}
    end
  end

  defp write_attempt(attempt, attrs), do: Repo.update(Attempt.changeset(attempt, attrs))
end
