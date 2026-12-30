defmodule GroupherServer.CMS.Import.Jobs do
  @moduledoc """
  社区导入任务的用户操作。权限和任务身份在同一事务内复核。

      社区准入 -> 按来源与命令创建或恢复任务 -> 选择目标与管理状态
  """

  import Ecto.Query, except: [update: 2]

  alias GroupherServer.{CMS, Repo}
  alias CMS.Import.{Archives, Attempts, Execution, Plans, Targets, Transaction}
  alias CMS.Import.Model.{Connection, Job}
  alias CMS.Import.Model.Job.{Attempt, Body}

  @quota 5
  @ttl_seconds 3600

  def create(community, actor, command_id, source) do
    Transaction.run(fn ->
      with {:ok, community} <- admit(community, actor),
           {:ok, source} <- authorize_source(community, actor, source),
           {:ok, connection} <- connection(community, source),
           {:ok, job} <- create_or_resume(community, actor, connection, command_id, source),
           {:ok, :pass} <- Plans.authorize(job, community, actor) do
        project(job)
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  def start_from_connection(community, actor, connection, command, %{platform: "github"} = source) do
    with true <- Repo.in_transaction?(),
         {:ok, site} <- admit(community, actor),
         {:ok, verified} <- connection(site, source),
         true <- verified.id == connection.id,
         {:ok, job} <- create_or_resume(site, actor, verified, command, source),
         {:ok, :pass} <- Plans.authorize(job, site, actor) do
      {:ok, project(job)}
    else
      false -> {:error, :import_intent_conflict}
      {:error, _} = error -> error
    end
  end

  defp authorize_source(community, actor, %{platform: "archive"} = source) do
    Archives.authorize(community, actor, source)
  end

  defp authorize_source(_, _, source), do: {:ok, source}

  defp connection(community, source) do
    identity = Map.put(source_identity(source), :community_id, community.id)

    case Repo.get_by(Connection, identity) do
      %Connection{status: :active} = connection ->
        {:ok, connection}

      %Connection{} ->
        {:error, :import_forbidden}

      nil ->
        attrs =
          Map.merge(identity, %{
            config: Map.drop(source, [:artifact_ref, :digest]),
            status: :active
          })

        Repo.insert(Connection.changeset(%Connection{}, attrs))
    end
  end

  defp source_identity(%{platform: "archive", source_key: key}) do
    %{platform: :archive, source_ref: key, connection_key: "archive"}
  end

  defp source_identity(source) do
    key = :crypto.hash(:sha256, Jason.encode!([source.branch, source.content_root]))

    %{
      platform: :github,
      source_ref: source.repo,
      connection_key: Base.encode16(key, case: :lower)
    }
  end

  defp create_or_resume(community, actor, connection, command_id, source) do
    identity = %{
      actor_id: actor.id,
      community_id: community.id,
      connection_id: connection.id,
      command_id: command_id
    }

    case Repo.get_by(Job, identity) do
      nil ->
        create_job(identity, source)

      %Job{source_info: saved} = job ->
        if saved == Map.new(source, fn {k, v} -> {Atom.to_string(k), v} end) do
          {:ok, job}
        else
          {:error, :import_intent_conflict}
        end
    end
  end

  defp create_job(identity, source) do
    now = DateTime.utc_now(:second)

    active =
      from(j in Job,
        where:
          j.community_id == ^identity.community_id and j.actor_id == ^identity.actor_id and
            j.status in [:analyzing, :reviewing, :failed] and j.expires_at > ^now and
            (j.status != :failed or j.retryable)
      )

    if Repo.aggregate(active, :count) >= @quota do
      {:error, :import_quota_exceeded}
    else
      attrs =
        Map.merge(identity, %{
          source_info: source,
          expires_at: DateTime.add(now, @ttl_seconds),
          status: :analyzing
        })

      with {:ok, job} <- Repo.insert(Job.changeset(%Job{}, attrs)),
           {:ok, _} <- Attempts.dispatch(job, 1, identity.command_id) do
        {:ok, job}
      end
    end
  end

  def get(community, id, actor) do
    Transaction.run(fn ->
      with {:ok, site} <- admit(community, actor),
           %Job{} = job <-
             Repo.get_by(Job, hash_id: id, community_id: site.id, actor_id: actor.id),
           {:ok, :pass} <- Plans.authorize(job, site, actor) do
        project(job)
      else
        nil -> Repo.rollback(:import_job_not_found)
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  def admit(community, actor) do
    case CMS.Gate.check_community_workflow_in_transaction(actor, :import_docs, community) do
      {:ok, canonical} -> {:ok, canonical}
      {:error, _} -> {:error, :import_forbidden}
    end
  end

  def cancel(community, id, actor) do
    change(community, id, actor, fn job, _ ->
      case status(job) do
        state when state in [:completed, :cancelled, :expired] ->
          {:ok, job}

        :applying ->
          {:error, :import_job_not_ready}

        _ ->
          Repo.delete_all(from(b in Body, where: b.job_id == ^job.id))
          update(job, %{status: :cancelled, retryable: false})
      end
    end)
  end

  def retry(community, id, actor, command_id, generation) do
    change(community, id, actor, fn job, canonical ->
      with {:ok, :pass} <- verify_retry_generation(job, command_id, generation) do
        if job.plan_revision > 0 do
          Execution.retry(job, canonical, actor, command_id)
        else
          retry_analysis(job, command_id)
        end
      end
    end)
  end

  # Job 锁内首次派发前核对失败集合。同键重放按该命令首次创建尝试前的失败事实复核。
  defp verify_retry_generation(job, command, generation) do
    first =
      Repo.one(
        from(a in Attempt,
          where: a.job_id == ^job.id and a.command_id == ^command,
          order_by: a.id,
          limit: 1
        )
      )

    expected =
      case first do
        nil ->
          retry_generation(job, status(job))

        %Attempt{attempt: number, plan_revision: revision, id: id}
        when number > 1 and revision == job.plan_revision ->
          failure_digest(job, id)

        _ ->
          nil
      end

    if is_binary(generation) and expected == generation do
      {:ok, :pass}
    else
      {:error, :import_intent_conflict}
    end
  end

  defp retry_analysis(job, command_id) do
    case Repo.get_by(Attempt, job_id: job.id, command_id: command_id) do
      %Attempt{attempt: 1} -> {:error, :import_intent_conflict}
      %Attempt{} -> {:ok, job}
      nil -> retry_failed(job, command_id)
    end
  end

  defp retry_failed(job, command_id) do
    if status(job) == :failed and job.retryable do
      last = Repo.aggregate(from(a in Attempt, where: a.job_id == ^job.id), :max, :attempt)

      with {:ok, updated} <- update(job, %{status: :analyzing, retryable: false, error_code: nil}),
           {:ok, _} <- Attempts.dispatch(updated, last + 1, command_id) do
        {:ok, updated}
      end
    else
      {:error, :import_job_not_ready}
    end
  end

  def select_targets(community, id, actor, input) do
    change(community, id, actor, fn job, canonical ->
      cond do
        status(job) != :reviewing and not (status(job) == :failed and job.plan_revision > 0) ->
          {:error, :import_job_not_ready}

        input.plan_revision != job.plan_revision ->
          {:error, :import_intent_conflict}

        true ->
          with {:ok, remaining} <- Targets.remaining(job, input.targets),
               {:ok, decisions} <- remaining_decisions(job, input.decisions),
               {:ok, revision} <- Targets.save(job, canonical, actor, remaining),
               {:ok, _} <-
                 Plans.save(
                   job,
                   canonical,
                   actor,
                   %{input | targets: remaining, decisions: decisions},
                   revision
                 ) do
            reset_plan(job, revision)
          end
      end
    end)
  end

  defp remaining_decisions(job, decisions) do
    keys = (job.result["completedUnits"] || []) |> Enum.flat_map(& &1["targetKeys"])
    {completed, pending} = Enum.split_with(decisions, &(&1.target_key in keys))

    if completed == [] do
      {:ok, pending}
    else
      with {:ok, {plan, _}} <- Plans.frozen(job),
           true <-
             Enum.all?(completed, fn row ->
               Targets.external_decision(row) in plan["decisions"]
             end) do
        {:ok, pending}
      else
        _ -> {:error, :import_intent_conflict}
      end
    end
  end

  defp reset_plan(job, revision) do
    if job.status == :failed do
      Repo.delete_all(from(b in Body, where: b.job_id == ^job.id))
    end

    result = Map.drop(job.result, ["confirmation", "unitFailures"])

    update(job, %{
      status: :reviewing,
      plan_revision: revision,
      progress: %{},
      result: result,
      error_code: nil,
      retryable: false
    })
  end

  defp change(community, id, actor, operation) do
    Transaction.run(fn ->
      with {:ok, canonical} <- admit(community, actor),
           {:ok, job} <- lock_owned(canonical.id, actor.id, id),
           {:ok, _} <- active_connection(job),
           {:ok, updated} <- operation.(job, canonical),
           {:ok, :pass} <- Plans.authorize(updated, canonical, actor) do
        project(updated)
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  defp active_connection(job) do
    case Repo.get_by(Connection,
           id: job.connection_id,
           community_id: job.community_id,
           status: :active
         ) do
      nil -> {:error, :import_forbidden}
      connection -> {:ok, connection}
    end
  end

  def lock_owned(community_id, actor_id, id) do
    query =
      from(j in Job,
        where: j.hash_id == ^id and j.community_id == ^community_id and j.actor_id == ^actor_id,
        lock: "FOR UPDATE"
      )

    case Repo.one(query) do
      nil -> {:error, :import_job_not_found}
      job -> {:ok, job}
    end
  end

  def update(job, attrs), do: Repo.update(Job.changeset(job, attrs))

  def status(job) do
    if job.status in [:analyzing, :reviewing, :processing, :failed] and
         DateTime.compare(job.expires_at, DateTime.utc_now(:second)) != :gt do
      :expired
    else
      job.status
    end
  end

  def project(job) do
    state = status(job)
    retryable = state == :failed and job.retryable

    %{
      job_id: job.hash_id,
      status: state,
      plan_revision: job.plan_revision,
      expires_at: job.expires_at,
      progress: job.progress,
      targets: Targets.project(job),
      source_collections: Plans.source_collections(job),
      plan: Plans.project(job),
      error_code: job.error_code,
      completed_units: job.result["completedUnits"] || [],
      unit_receipts: job.result["unitReceipts"] || %{},
      retryable: retryable,
      retry_generation: retry_generation(job, state),
      actions: actions(state, retryable, job.plan_revision)
    }
  end

  defp retry_generation(job, :failed), do: failure_digest(job, nil)
  defp retry_generation(_, _), do: nil

  defp failure_digest(job, before_id) do
    query =
      from(a in Attempt,
        where:
          a.job_id == ^job.id and a.plan_revision == ^job.plan_revision and a.status == :failed,
        order_by: [a.phase, a.unit_id, a.attempt],
        select: {a.phase, a.unit_id, a.attempt}
      )

    query = if before_id, do: from(a in query, where: a.id < ^before_id), else: query
    failures = Repo.all(query)
    facts = Enum.map(failures, &Tuple.to_list/1)
    CMS.Import.Datasets.digest(Jason.encode!([job.hash_id, job.plan_revision, facts]))
  end

  defp actions(:analyzing, _, _), do: [:cancel]
  defp actions(:reviewing, _, _), do: [:cancel, :select_targets]
  defp actions(:failed, true, rev) when rev > 0, do: [:cancel, :retry, :select_targets]
  defp actions(:failed, false, rev) when rev > 0, do: [:cancel, :select_targets]
  defp actions(:failed, true, _), do: [:cancel, :retry]
  defp actions(:processing, _, _), do: [:cancel]
  defp actions(_, _, _), do: []

  @doc "在调用方事务内锁定确认后的执行单元或恢复原回执。"
  defdelegate lock_unit(principal, input), to: CMS.Import.Units, as: :lock

  @doc "在同一事务内保存执行结果及保留决定。"
  defdelegate finish_unit(locked, receipt), to: CMS.Import.Units, as: :finish
end
