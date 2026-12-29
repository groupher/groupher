defmodule GroupherServer.CMS.Outbox.InteractionQueue do
  @moduledoc """
  互动消费者的有界领取、确认、失败和租约恢复合同。

      ConsumerTodo -> claim generation -> domain transaction -> confirmation
  """

  import Ecto.Query

  alias GroupherServer.{CMS, Repo}
  alias CMS.Interactions.Model.{ConsumerProgress, ConsumerTodo, InteractionEvent}

  @max_attempts 8
  @lease_seconds 30

  @doc "由派发维护的目标进度领取公平份额，逐目标只探测最早合格待办。"
  def targets(consumer, limit \\ 25) when is_integer(limit) and limit > 0 and limit <= 25 do
    query = targets_query(consumer, limit, DateTime.utc_now(:second))
    {:ok, Repo.all(query)}
  end

  @doc "返回实际公平领取查询，供 PostgreSQL 执行计划验收。"
  def targets_query(consumer, limit, now) when is_integer(limit) and limit > 0 and limit <= 25 do
    oldest =
      from(t in ConsumerTodo,
        where:
          t.consumer == ^consumer and t.target_type == parent_as(:progress).target_type and
            t.target_ref == parent_as(:progress).target_ref and
            t.type == parent_as(:progress).type and
            t.emotion == parent_as(:progress).emotion and
            t.scope_ref == parent_as(:progress).scope_ref,
        where: t.status == :pending and t.available_at <= ^now,
        order_by: t.id,
        limit: 1,
        select: map(t, [:id, :target_type, :target_ref, :type, :emotion, :scope_ref])
      )

    from(p in ConsumerProgress,
      as: :progress,
      inner_lateral_join: t in subquery(oldest),
      on: true,
      where:
        p.consumer == ^consumer and p.status == :pending and p.requested > p.applied and
          p.available_at <= ^now,
      order_by: [asc: p.oldest_pending_at, asc: p.id],
      limit: ^limit,
      select: t
    )
  end

  @doc "对指定消费者领取有限工作，返回当前租约及精确 generation。"
  def claim(consumer, limit \\ 500) when is_integer(limit) and limit > 0 and limit <= 500 do
    now = DateTime.utc_now(:second)
    expires = DateTime.add(now, @lease_seconds, :second)

    selected =
      from(t in ConsumerTodo,
        where: t.consumer == ^consumer and t.status == :pending and t.available_at <= ^now,
        order_by: [asc: t.id],
        select: %{id: t.id},
        limit: ^limit,
        lock: "FOR UPDATE SKIP LOCKED"
      )

    query =
      from(t in ConsumerTodo, join: s in "selected_claims", on: t.id == s.id, select: t)
      |> with_cte("selected_claims", as: ^selected, materialized: true)

    {_count, claimed} =
      Repo.update_all(query,
        set: [status: :claimed, lease_until: expires, updated_at: now],
        inc: [generation: 1]
      )

    {:ok, Enum.sort_by(claimed, & &1.id)}
  end

  @doc "后续事务内按实际领取 identity 和 generation 集合锁定待办。"
  def lock_batch(claims) when length(claims) in 1..500 do
    now = DateTime.utc_now(:second)
    identities = Enum.map(claims, &Map.take(&1, [:id, :generation]))

    rows =
      Repo.all(
        from(t in ConsumerTodo,
          join: v in values(identities, %{id: :integer, generation: :integer}),
          on: t.id == v.id and t.generation == v.generation,
          where: t.status == :claimed and t.lease_until > ^now,
          order_by: t.id,
          lock: "FOR UPDATE"
        )
      )

    if length(rows) == length(claims) do
      {:ok, rows}
    else
      {:error, :stale_interaction_claim}
    end
  end

  @doc "确认实际处理成功的逐事件集合，无需逐事件发送 SQL。"
  def confirm_batch([], _status), do: {:ok, 0}

  def confirm_batch(claims, status)
      when status in [:done, :terminated] and length(claims) <= 500 do
    now = DateTime.utc_now(:second)
    identities = Enum.map(claims, &Map.take(&1, [:id, :generation]))

    {count, returned} =
      Repo.update_all(
        from(t in ConsumerTodo,
          join: v in values(identities, %{id: :integer, generation: :integer}),
          on: t.id == v.id and t.generation == v.generation,
          where: t.status == :claimed and t.lease_until > ^now,
          select: t.id
        ),
        set: [status: status, completed_at: now, lease_until: nil, updated_at: now]
      )

    if count == length(claims) and Enum.sort(returned) == Enum.sort(Enum.map(claims, & &1.id)) do
      {:ok, count}
    else
      {:error, :stale_interaction_claim}
    end
  end

  @doc "返回仍保留的可靠源身份查询，供已关闭恢复窗口的 Analysis 账本清理。"
  def source_identity_query, do: from(e in InteractionEvent, select: %{id: e.id})

  @doc "返回当前尚未交接或入账的最早动作时间查询。"
  def analysis_pending_query(article_id, type, emotion) do
    from(e in InteractionEvent,
      left_join: t in ConsumerTodo,
      on: t.event_id == e.id and t.consumer == "analysis",
      where:
        e.target_type == :article and e.stable_target_ref == ^article_id and e.type == ^type and
          e.emotion == ^emotion,
      where: e.wakeup_pending or is_nil(t.id) or t.status in [:pending, :claimed, :failed],
      select: min(e.occurred_at)
    )
  end

  @doc "判断消费者是否有到期待办或需要恢复的领取。"
  def pending?(consumer) do
    now = DateTime.utc_now(:second)

    Repo.exists?(
      from(t in ConsumerTodo,
        where:
          t.consumer == ^consumer and
            ((t.status == :pending and t.available_at <= ^now) or
               (t.status == :claimed and t.lease_until <= ^now))
      )
    )
  end

  @doc "按消费者探测到期待办及过期租约。"
  def ready_todo_query(consumer, now) do
    from(t in due_todos(now), where: t.consumer == ^consumer)
  end

  defp due_todos(now) do
    from(t in ConsumerTodo,
      where:
        (t.status == :pending and t.available_at <= ^now) or
          (t.status == :claimed and t.lease_until <= ^now),
      select: 1
    )
  end

  @doc "用每个候选消费者的有界存在探针，一次读取全部已就绪角色。"
  def ready_consumers([], _now), do: {:ok, MapSet.new()}

  def ready_consumers(consumers, now) do
    roles = Enum.map(consumers, &%{consumer: &1})

    pending = from(t in due_todos(now), where: t.consumer == parent_as(:role).consumer)

    ready =
      Repo.all(
        from(r in values(roles, %{consumer: :string}),
          as: :role,
          where: exists(subquery(pending)),
          select: r.consumer
        )
      )

    {:ok, MapSet.new(ready)}
  end

  @doc "锁定一次有效领取，领域效果与后续确认应在同一事务内完成。"
  def lock(%ConsumerTodo{} = todo) do
    now = DateTime.utc_now(:second)

    case Repo.one(
           from(t in ConsumerTodo,
             where:
               t.id == ^todo.id and t.generation == ^todo.generation and t.status == :claimed and
                 t.lease_until > ^now,
             lock: "FOR UPDATE"
           )
         ) do
      nil -> {:error, :stale_interaction_claim}
      current -> {:ok, current}
    end
  end

  @doc "仅确认当前有效领取；迟到工作者无法覆盖新领取。"
  def confirm(%ConsumerTodo{} = todo) do
    now = DateTime.utc_now(:second)

    query =
      from(t in ConsumerTodo,
        where:
          t.id == ^todo.id and t.generation == ^todo.generation and t.status == :claimed and
            t.lease_until > ^now
      )

    case Repo.update_all(query,
           set: [status: :done, completed_at: now, lease_until: nil, updated_at: now]
         ) do
      {1, _} -> {:ok, :confirmed}
      {0, _} -> {:error, :stale_interaction_claim}
    end
  end

  @doc "单项失败后持久退避，达到上限保留 Failed 及恢复依据。"
  def fail(%ConsumerTodo{} = todo, reason) do
    Repo.transact_result(fn ->
      with {:ok, current} <- lock(todo) do
        now = DateTime.utc_now(:second)
        attempts = current.attempts + 1
        status = if attempts >= @max_attempts, do: :failed, else: :pending
        delay = min(Integer.pow(2, min(attempts - 1, 6)), 60)

        attrs = [
          status: status,
          attempts: attempts,
          failure_reason: failure_code(reason),
          available_at: DateTime.add(now, delay, :second),
          lease_until: nil,
          updated_at: now
        ]

        case Repo.update_all(from(t in ConsumerTodo, where: t.id == ^current.id), set: attrs) do
          {1, _} -> {:ok, status}
          _ -> {:error, :interaction_failure_registration_missing}
        end
      end
    end)
  end

  @doc "有界恢复过期领取，增进 generation，使旧消费者立即失效。"
  def recover(consumer, limit \\ 500) when is_integer(limit) and limit > 0 and limit <= 500 do
    now = DateTime.utc_now(:second)

    selected =
      from(t in ConsumerTodo,
        where: t.consumer == ^consumer and t.status == :claimed and t.lease_until <= ^now,
        order_by: [asc: t.lease_until, asc: t.id],
        select: %{id: t.id},
        limit: ^limit,
        lock: "FOR UPDATE SKIP LOCKED"
      )

    query =
      from(t in ConsumerTodo, join: s in "selected_expired", on: t.id == s.id)
      |> with_cte("selected_expired", as: ^selected, materialized: true)

    {count, _} =
      Repo.update_all(query,
        set: [status: :pending, lease_until: nil, updated_at: now],
        inc: [generation: 1]
      )

    {:ok, count}
  end

  defp failure_code(reason) when is_atom(reason), do: Atom.to_string(reason)
  defp failure_code({reason, _}) when is_atom(reason), do: Atom.to_string(reason)
  defp failure_code(_), do: "consumer_error"

  @doc "按失败代次重新开放单项工作，保留累计失败次数。"
  def retry_failed(id, expected_generation) do
    now = DateTime.utc_now(:second)

    query =
      from(t in ConsumerTodo,
        where: t.id == ^id and t.status == :failed and t.generation == ^expected_generation
      )

    case Repo.update_all(query,
           set: [status: :pending, available_at: now, updated_at: now],
           inc: [generation: 1]
         ) do
      {1, _} -> {:ok, :retried}
      _ -> {:error, :stale_interaction_claim}
    end
  end
end
