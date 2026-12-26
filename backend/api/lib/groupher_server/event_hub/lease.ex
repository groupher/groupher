defmodule GroupherServer.EventHub.Lease do
  @moduledoc """
  单项领取与受代次保护的状态变更。

      到期待办 -> 领取快照 -> 条件确认或失败
  """

  import Ecto.Query

  alias GroupherServer.Repo

  @doc "只领取已到期工作或已过期的领取，返回数据库确认后的记录。"
  def claim(query, id) do
    with {:ok, id} <- identity(id) do
      query = from(w in query, where: w.id == ^id)
      with_lock(query, :not_claimable, fn -> claim_locked(query) end)
    end
  end

  defp claim_locked(query) do
    query =
      from(w in query,
        where:
          (w.status == :pending and w.available_at <= fragment("clock_timestamp()")) or
            (w.status == :claimed and w.lease_until <= fragment("clock_timestamp()")),
        update: [
          set: [
            status: :claimed,
            lease_until:
              fragment("date_trunc('second', clock_timestamp()) + interval '30 seconds'"),
            updated_at: fragment("date_trunc('second', clock_timestamp())")
          ],
          inc: [claim_generation: 1, attempts: 1]
        ],
        select: w
      )

    case Repo.update_all(query, []) do
      {1, [claim]} -> {:ok, claim}
      {0, []} -> {:error, :not_claimable}
    end
  end

  @doc "按持久领取身份及有效租约更新，拒绝陈旧结果。"
  def finish(query, id, generation, updates)
      when is_integer(generation) and generation in 1..9_223_372_036_854_775_807 do
    with {:ok, id} <- identity(id) do
      query =
        from(w in query,
          where: w.id == ^id and w.status == :claimed and w.claim_generation == ^generation
        )

      with_lock(query, :stale_claim, fn -> finish_locked(query, updates) end)
    end
  end

  def finish(_, _, _, _), do: {:error, :invalid_claim}

  defp identity(id) when is_binary(id) and byte_size(id) == 36 do
    case Ecto.UUID.cast(id) do
      {:ok, uuid} -> {:ok, uuid}
      :error -> {:error, :invalid_claim}
    end
  end

  defp identity(_), do: {:error, :invalid_claim}

  defp with_lock(query, missing, run) do
    Repo.transact_result(fn ->
      # UPDATE 的条件和赋值表达式都可能在等待行锁前求值。
      selection =
        from(w in exclude(query, :update),
          lock: "FOR UPDATE",
          select: w.id
        )

      case Repo.one(selection) do
        nil -> {:error, missing}
        _ -> run.()
      end
    end)
  end

  defp finish_locked(query, updates) do
    query =
      from(w in query,
        where: w.lease_until > fragment("clock_timestamp()"),
        update: [
          set: [lease_until: nil, updated_at: fragment("date_trunc('second', clock_timestamp())")]
        ],
        select: w
      )

    case Repo.update_all(query, updates) do
      {1, [current]} -> {:ok, current}
      {0, []} -> {:error, :stale_claim}
    end
  end

  @doc "失败只记录受控分类。退避保留尝试数和等待起点。"
  def fail(query, id, generation, reason, delay)
      when is_atom(reason) and reason not in [nil, true, false] do
    code = Atom.to_string(reason)

    cond do
      byte_size(code) > 128 or not Regex.match?(~r/^[a-z][a-z0-9_]*$/, code) ->
        {:error, :invalid_failure}

      delay == :terminal ->
        finish(query, id, generation,
          set: [status: :failed, last_error_code: code],
          inc: [failure_generation: 1]
        )

      is_integer(delay) and delay in 1..86_400 ->
        query =
          from(w in query,
            update: [
              set: [
                available_at:
                  fragment(
                    "date_trunc('second', clock_timestamp()) + ? * interval '1 second'",
                    ^delay
                  )
              ]
            ]
          )

        finish(query, id, generation, set: [status: :pending, last_error_code: code])

      true ->
        {:error, :invalid_failure}
    end
  end

  def fail(_, _, _, _, _), do: {:error, :invalid_failure}
end
