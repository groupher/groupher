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

  @doc "在独立事务内按稳定顺序锁定候选，随后一次更新全部领取。"
  def claim_batch(query, limit) when is_integer(limit) and limit in 1..100 do
    if Repo.in_transaction?() do
      {:error, :transaction_owner_required}
    else
      Repo.transact_result(fn ->
        case locked_candidates(query, limit) do
          [] -> {:ok, []}
          rows -> claim_ids(query, Enum.map(rows, & &1.id))
        end
      end)
    end
  end

  def claim_batch(_, _), do: {:error, :invalid_limit}

  @doc false
  def lock_group(query, limit) when is_integer(limit) and limit in 1..100 do
    if Repo.in_transaction?() do
      {:ok, locked_candidates(query, limit)}
    else
      {:error, :transaction_required}
    end
  end

  def lock_group(_, _), do: {:error, :invalid_limit}

  defp locked_candidates(query, limit) do
    Repo.all(
      from(w in exclude(query, :update),
        where:
          (w.status == :pending and w.available_at <= fragment("statement_timestamp()")) or
            (w.status == :claimed and w.lease_until <= fragment("statement_timestamp()")),
        limit: ^limit,
        lock: "FOR UPDATE SKIP LOCKED"
      )
    )
  end

  @doc false
  def recheck_group([first | _] = rows) do
    ids = Enum.map(rows, & &1.id)

    query =
      from(w in first.__struct__,
        where: w.id in ^ids and w.listener_key == ^first.listener_key,
        order_by: w.id,
        lock: "FOR UPDATE"
      )

    current = Repo.all(query)
    before = Map.new(rows, &{&1.id, &1.claim_generation})

    if length(current) == length(rows) and
         Enum.all?(current, &(before[&1.id] == &1.claim_generation)) do
      {:ok, current}
    else
      {:error, :stale_claim}
    end
  end

  defp claim_ids(query, ids) do
    query = from(w in exclude(query, :order_by), where: w.id in ^ids)
    {count, rows} = Repo.update_all(claim_query(query), [])
    claimed = Map.new(rows, &{&1.id, &1})

    if count == length(ids) and Enum.sort(Map.keys(claimed)) == Enum.sort(ids) do
      {:ok, Enum.map(ids, &Map.fetch!(claimed, &1))}
    else
      {:error, :incomplete_claim}
    end
  end

  defp claim_query(query) do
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
  end

  defp claim_locked(query) do
    case Repo.update_all(claim_query(query), []) do
      {1, [claim]} -> {:ok, claim}
      {0, []} -> {:error, :not_claimable}
    end
  end

  @doc false
  def lock_batch(model, listener, claims) do
    ids = Enum.map(claims, & &1.id)

    query =
      from(w in model,
        where: w.id in ^ids and w.listener_key == ^listener and w.status == :claimed,
        order_by: w.id,
        lock: "FOR UPDATE"
      )

    rows = Repo.all(query)
    by_id = Map.new(rows, &{&1.id, &1})

    valid =
      Enum.all?(claims, fn claim ->
        case Map.get(by_id, claim.id) do
          %{claim_generation: generation} -> generation == claim.claim_generation
          nil -> false
        end
      end)

    if valid and length(rows) == length(ids) do
      active =
        from(w in model, where: w.id in ^ids and w.lease_until > fragment("clock_timestamp()"))

      if Repo.aggregate(active, :count) == length(ids) do
        {:ok, Enum.map(ids, &Map.fetch!(by_id, &1))}
      else
        {:error, :stale_claim}
      end
    else
      {:error, :stale_claim}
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

  @doc false
  def failure_code(reason) when is_atom(reason) and reason not in [nil, true, false] do
    code = Atom.to_string(reason)

    if byte_size(code) <= 128 and Regex.match?(~r/\A[a-z][a-z0-9_]*\z/, code) do
      {:ok, code}
    else
      {:error, :invalid_failure}
    end
  end

  def failure_code(_), do: {:error, :invalid_failure}

  @doc "失败只记录受控分类。退避保留尝试数和等待起点。"
  def fail(query, id, generation, reason, delay) do
    with {:ok, code} <- failure_code(reason) do
      fail_with_code(query, id, generation, code, delay)
    end
  end

  defp fail_with_code(query, id, generation, code, delay) do
    cond do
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
end
