defmodule GroupherServer.CMS.Outbox.InteractionQueue do
  @moduledoc """
  互动消费者的有界领取、确认、失败和租约恢复合同。

      ConsumerTodo -> claim generation -> domain transaction -> confirmation
  """

  import Ecto.Query

  alias GroupherServer.{CMS, Repo}
  alias CMS.Interactions.Model.{ConsumerProgress, ConsumerTodo}

  @max_attempts 8
  @lease_seconds 30

  @doc "按实际合格待办的最老 identity 选择不同目标，避免热点占满扫描份额。"
  def targets(consumer, limit \\ 25) when is_integer(limit) and limit > 0 and limit <= 25 do
    now = DateTime.utc_now(:second)

    oldest =
      from(t in ConsumerTodo,
        left_join: p in ConsumerProgress,
        on:
          p.consumer == t.consumer and p.target_type == t.target_type and
            p.target_ref == t.target_ref and p.type == t.type and p.emotion == t.emotion and
            p.scope_ref == t.scope_ref,
        where: t.consumer == ^consumer and t.status == :pending and t.available_at <= ^now,
        where: is_nil(p.id) or (p.status == :pending and p.available_at <= ^now),
        distinct: [t.target_type, t.target_ref, t.type, t.emotion, t.scope_ref],
        order_by: [
          asc: t.target_type,
          asc: t.target_ref,
          asc: t.type,
          asc: t.emotion,
          asc: t.scope_ref,
          asc: t.id
        ],
        select: map(t, [:id, :target_type, :target_ref, :type, :emotion, :scope_ref])
      )

    candidates = Repo.all(from(t in subquery(oldest), order_by: [asc: t.id], limit: ^limit))
    {:ok, candidates}
  end

  @doc "对指定消费者领取有限工作，返回当前租约及精确 generation。"
  def claim(consumer, limit \\ 500) when is_integer(limit) and limit > 0 and limit <= 500 do
    Repo.transact_result(fn ->
      now = DateTime.utc_now(:second)
      expires = DateTime.add(now, @lease_seconds, :second)

      ids =
        Repo.all(
          from(t in ConsumerTodo,
            where: t.consumer == ^consumer and t.status == :pending and t.available_at <= ^now,
            order_by: [asc: t.id],
            select: t.id,
            limit: ^limit,
            lock: "FOR UPDATE SKIP LOCKED"
          )
        )

      {count, claimed} =
        Repo.update_all(from(t in ConsumerTodo, where: t.id in ^ids, select: t),
          set: [status: :claimed, lease_until: expires, updated_at: now],
          inc: [generation: 1]
        )

      if count == length(ids) do
        {:ok, Enum.sort_by(claimed, & &1.id)}
      else
        {:error, :interaction_claim_incomplete}
      end
    end)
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
    Repo.transact_result(fn ->
      now = DateTime.utc_now(:second)

      ids =
        Repo.all(
          from(t in ConsumerTodo,
            where: t.consumer == ^consumer and t.status == :claimed and t.lease_until <= ^now,
            order_by: [asc: t.lease_until, asc: t.id],
            select: t.id,
            limit: ^limit,
            lock: "FOR UPDATE SKIP LOCKED"
          )
        )

      {count, _} =
        Repo.update_all(from(t in ConsumerTodo, where: t.id in ^ids),
          set: [status: :pending, lease_until: nil, updated_at: now],
          inc: [generation: 1]
        )

      {:ok, count}
    end)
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
