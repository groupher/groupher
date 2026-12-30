defmodule GroupherServer.CMS.Import.Reconciliation do
  @moduledoc """
  对账仅查询已登记实例。先在事务外取证，再按原任务、尝试和权限复核。
  失败只开放用户重试，不能从对账直接派发或补造完成凭据。

      查找未终结尝试 -> 查询原实例 -> 锁内复核并登记失败
  """

  import Ecto.Query

  alias GroupherServer.{Accounts, CMS, EventHub, Repo}
  alias CMS.Import.{Attempts, Dispatch, DocAssets, Jobs}
  alias CMS.Import.Model.Job
  alias CMS.Import.Model.Job.Attempt
  alias CMS.Model.Community
  alias EventHub.Model.{Event, WorkItem}

  @doc "按当前操作者和社区读取任务，查证原实例后返回最新投影。"
  def reconcile(%Community{} = community, job_id, %Accounts.Model.User{} = actor) do
    with {:ok, job} <- Jobs.get(community, job_id, actor) do
      case job.status do
        :analyzing -> observe(community, actor, job)
        :processing -> observe_units(community, actor, job)
        _ -> {:ok, job}
      end
    end
  end

  @doc "定时处理已派发但仍未收到终态的任务，按分钟轮换有界分片。"
  def run do
    case EventHub.live_registry(:doc_import) do
      {:ok, _} ->
        with {:ok, result} <- sweep(DateTime.utc_now(:second)),
             {:ok, cleanup} <- DocAssets.cleanup_expired() do
          {:ok, Map.put(result, :image_cleanup, cleanup)}
        end

      {:error, :event_hub_disabled} ->
        {:ok, :disabled}

      {:error, _} = error ->
        error
    end
  end

  @expiry_batch 32

  @doc "传入时间仅选择分钟批次。候选范围及锁内执行期限始终使用当前 UTC 时间。"
  def sweep(%DateTime{} = selection_time) do
    now = DateTime.utc_now(:second)
    cutoff = DateTime.add(now, -60)
    shard = rem(div(DateTime.to_unix(selection_time), 60), 5)

    analysis_cutoff = DateTime.add(now, -Attempt.seconds("analyze"))
    apply_cutoff = DateTime.add(now, -Attempt.seconds("apply"))

    scope =
      from(j in Job,
        join: a in Attempt,
        on: a.job_id == j.id,
        join: actor in Accounts.Model.User,
        on: actor.id == j.actor_id,
        where:
          ((j.status == :analyzing and a.phase == "analyze") or
             (j.status == :processing and a.phase == "apply" and
                a.plan_revision == j.plan_revision)) and
            j.expires_at > ^now and a.status in [:pending, :claimed],
        order_by: [asc: a.updated_at, asc: a.id],
        select: {j.community_id, j.hash_id, actor, a}
      )

    # 已到期的本地裁决不与远端探测共用十条配额。单个拒绝不能挡住其他尝试。
    due =
      from([_, a, _] in scope,
        where:
          (a.phase == "analyze" and a.inserted_at <= ^analysis_cutoff) or
            (a.phase == "apply" and a.inserted_at <= ^apply_cutoff)
      )

    pending =
      from([j, a, _] in scope,
        where:
          fragment("mod(?, 5)", j.id) == ^shard and a.updated_at < ^cutoff and
            ((a.phase == "analyze" and a.inserted_at > ^analysis_cutoff) or
               (a.phase == "apply" and a.inserted_at > ^apply_cutoff)),
        limit: 10
      )

    expired = expiry_batch(due, selection_time)
    due_results = Enum.map(expired, fn {_, job_id, _, attempt} -> expire(job_id, attempt) end)

    remote_results =
      Enum.map(Repo.all(pending), fn {id, job_id, actor, attempt} ->
        with {:ok, projection} <- Jobs.get(%Community{id: id}, job_id, actor) do
          observe_attempt(projection, attempt)
        end
      end)

    results = due_results ++ remote_results
    {:ok, %{checked: length(results), failed: Enum.count(results, &match?({:error, _}, &1))}}
  end

  # 每分钟轮换一批，尾批不足时从头补齐。无权记录不会持续占用首批。
  defp expiry_batch(scope, now) do
    count = Repo.aggregate(scope, :count)

    if count <= @expiry_batch do
      Repo.all(limit(scope, @expiry_batch))
    else
      pages = div(count + @expiry_batch - 1, @expiry_batch)
      page = rem(div(DateTime.to_unix(now), 60), pages)
      rows = Repo.all(from(row in scope, offset: ^(page * @expiry_batch), limit: @expiry_batch))
      remaining = @expiry_batch - length(rows)

      if remaining == 0 do
        rows
      else
        rows ++ Repo.all(limit(scope, ^remaining))
      end
    end
  end

  defp observe(community, actor, projection) do
    with {:ok, attempt} <- current(community.id, actor.id, projection.job_id) do
      observe_attempt(projection, attempt)
    end
  end

  defp observe_units(community, actor, projection) do
    attempts =
      Repo.all(
        from(a in Attempt,
          join: j in Job,
          on: j.id == a.job_id,
          where:
            j.hash_id == ^projection.job_id and j.community_id == ^community.id and
              j.actor_id == ^actor.id and a.phase == "apply" and
              a.plan_revision == ^projection.plan_revision and
              a.status in [:pending, :claimed],
          order_by: [asc: a.updated_at, asc: a.id],
          select: a
        )
      )

    {due, pending} = Enum.split_with(attempts, &Attempt.due?/1)

    {latest, error} =
      Enum.reduce(due ++ Enum.take(pending, 10), {projection, nil}, fn attempt,
                                                                       {current, error} ->
        case observe_attempt(current, attempt) do
          {:ok, updated} -> {updated, error}
          {:error, reason} -> {current, error || reason}
        end
      end)

    if error, do: {:error, error}, else: {:ok, latest}
  end

  defp observe_attempt(projection, attempt) do
    if Attempt.due?(attempt) do
      expire(projection.job_id, attempt)
    else
      result =
        with {:ok, payload} <- source(projection.job_id, attempt),
             {:ok, status} <- Dispatch.status(payload) do
          {:ok, {payload, status}}
        end

      # 远端请求期间也可能跨过截止时间。终态写入仍由锁内复核决定。
      case {Attempt.due?(attempt), result} do
        {true, _} -> expire(projection.job_id, attempt)
        {false, {:ok, {payload, status}}} -> resolve(projection, attempt, payload, status)
        {false, {:error, _} = error} -> error
      end
    end
  end

  defp expire(job_id, attempt) do
    payload = %{
      job_id: job_id,
      phase: attempt.phase,
      attempt: attempt.attempt,
      plan_revision: attempt.plan_revision,
      unit_id: attempt.unit_id || ""
    }

    if Dispatch.valid_payload?(payload) and attempt.instance_id == Dispatch.instance_id(payload) do
      Attempts.exhaust(payload, "import_execution_timeout")
    else
      {:error, :import_attempt_unknown}
    end
  end

  defp current(community_id, actor_id, job_id) do
    query =
      from(a in Attempt,
        join: j in Job,
        on: j.id == a.job_id,
        where:
          j.hash_id == ^job_id and j.community_id == ^community_id and j.actor_id == ^actor_id and
            a.phase == "analyze",
        order_by: [desc: a.attempt],
        limit: 1,
        select: a
      )

    case Repo.one(query) do
      %Attempt{} = attempt -> {:ok, attempt}
      nil -> {:error, :import_attempt_unknown}
    end
  end

  defp source(job_id, attempt) do
    with {:ok, registry} <- EventHub.live_registry(:doc_import),
         %Event{} = record <- event(job_id, attempt),
         {:ok, event} <- EventHub.source_event(registry, record.id, :doc_import_requested, 1),
         true <- Dispatch.valid_payload?(event.payload),
         true <-
           event.payload == %{
             job_id: job_id,
             phase: attempt.phase,
             attempt: attempt.attempt,
             plan_revision: attempt.plan_revision,
             unit_id: attempt.unit_id || ""
           },
         true <- attempt.instance_id == Dispatch.instance_id(event.payload) do
      {:ok, event.payload}
    else
      _ -> {:error, :import_attempt_unknown}
    end
  end

  defp event(job_id, attempt) do
    Repo.get_by(Event,
      type: "doc_import_requested",
      operation_ref: job_id,
      suboperation_ref: attempt.instance_id
    )
  end

  # 只读探测不持锁。Attempts.exhaust 独占写事务，按原事件键复核权限、
  # 当前尝试和任务状态，避免在外部请求期间占用锁或改变业务锁序。
  defp resolve(_, _, payload, status) when status in ["errored", "terminated"] do
    Attempts.exhaust(payload, "import_workflow_failed")
  end

  defp resolve(projection, %Attempt{status: :pending} = attempt, payload, "unknown") do
    if delivery_failed?(projection.job_id, attempt) do
      Attempts.exhaust(payload, "import_dispatch_unavailable")
    else
      {:ok, projection}
    end
  end

  defp resolve(projection, _, _, _), do: {:ok, projection}

  defp delivery_failed?(job_id, attempt) do
    case event(job_id, attempt) do
      %Event{dispatch_status: :failed} ->
        true

      %Event{dispatch_status: :dispatched, id: id} ->
        Repo.exists?(
          from(w in WorkItem,
            where:
              w.event_id == ^id and w.listener_key == "doc_import_dispatch" and
                w.status == :failed
          )
        )

      _ ->
        false
    end
  end
end
