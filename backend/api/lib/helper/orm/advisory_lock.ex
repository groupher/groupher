defmodule Helper.ORM.AdvisoryLock do
  @moduledoc """
  Owns the PostgreSQL transaction-scoped advisory lock primitive.

      domain lock identity
          -> AdvisoryLock
          -> Repo connection / pg_advisory_xact_lock
          -> callback transaction

  Business modules own lock identity, ordering, telemetry, and error policy.
  This module only normalizes the key and executes the database primitive on
  the current transaction connection.
  """

  import Ecto.Query
  alias GroupherServer.Repo

  @doc "Acquires a transaction-scoped advisory lock on the current connection."
  @spec acquire!(binary() | integer()) :: {:ok, :acquired}
  def acquire!(lock_key) when is_integer(lock_key) or is_binary(lock_key) do
    acquire!(lock_key, :exclusive)
  end

  @doc "Holds the shared or exclusive form of the same database key until the transaction ends."
  def acquire!(lock_key, mode) when mode in [:shared, :exclusive] do
    key = normalize_key(lock_key)

    query =
      case mode do
        :shared -> from(l in fragment("pg_advisory_xact_lock_shared(?::bigint)", ^key), select: 1)
        :exclusive -> from(l in fragment("pg_advisory_xact_lock(?::bigint)", ^key), select: 1)
      end

    1 = Repo.one!(query)
    {:ok, :acquired}
  end

  @doc """
  在当前事务内按调用方提供的顺序获取共享锁或独占锁。序号保留业务身份的顺序，
  避免按散列值重新排序。空批次无需访问数据库。
  """
  @spec acquire_batch!([binary() | integer()], :shared | :exclusive) :: {:ok, :acquired}
  def acquire_batch!([], mode) when mode in [:shared, :exclusive], do: {:ok, :acquired}

  def acquire_batch!(lock_keys, mode) when is_list(lock_keys) and mode in [:shared, :exclusive] do
    lock_keys
    |> Enum.chunk_every(10_000)
    |> Enum.each(&lock_batch!(&1, mode))

    {:ok, :acquired}
  end

  defp lock_batch!(lock_keys, mode) do
    keys = Enum.map(lock_keys, &normalize_key/1)

    rows = Enum.with_index(keys, fn key, position -> %{lock_key: key, position: position} end)
    types = %{lock_key: :integer, position: :integer}
    items = from(item in values(rows, types), order_by: item.position)

    query =
      case mode do
        :shared ->
          from(item in items,
            select: fragment("pg_advisory_xact_lock_shared(?)::text", item.lock_key)
          )

        :exclusive ->
          from(item in items, select: fragment("pg_advisory_xact_lock(?)::text", item.lock_key))
      end

    true = length(Repo.all(query)) == length(keys)
  end

  @doc """
  按输入顺序获取绑定共享锁。逐键尝试，遇到竞争时检查当前连接已持有的父独占锁。
  父锁未独占时在当前键等待，阻止后续绑定提前加锁。父锁须已由调用方取得。
  """
  @spec acquire_shared_scoped_batch!([{binary() | integer(), binary() | integer()}]) ::
          {:ok, :acquired}
  def acquire_shared_scoped_batch!([]), do: {:ok, :acquired}

  def acquire_shared_scoped_batch!(pairs) when is_list(pairs) do
    pairs
    |> Enum.chunk_every(10_000)
    |> Enum.each(&lock_scoped_batch!/1)

    {:ok, :acquired}
  end

  defp lock_scoped_batch!(pairs) do
    rows =
      Enum.with_index(pairs, fn {key, parent}, position ->
        %{lock_key: normalize_key(key), parent_key: normalize_key(parent), position: position}
      end)

    types = %{lock_key: :integer, parent_key: :integer, position: :integer}
    held = exclusive_parent()

    query =
      from(item in values(rows, types),
        as: :item,
        order_by: item.position,
        select:
          fragment(
            "CASE WHEN pg_try_advisory_xact_lock_shared(?) THEN TRUE WHEN ? THEN TRUE ELSE pg_advisory_xact_lock_shared(?)::text IS NOT NULL END",
            item.lock_key,
            exists(subquery(held)),
            item.lock_key
          )
      )

    results = Repo.all(query)
    true = length(results) == length(pairs) and Enum.all?(results, &(&1 == true))
  end

  defp exclusive_parent do
    from(held in "pg_locks",
      where: held.pid == fragment("pg_backend_pid()") and held.locktype == "advisory",
      where: held.granted and held.mode == "ExclusiveLock" and held.objsubid == 1,
      where:
        fragment("?::bigint", held.classid) ==
          fragment("(? >> 32) & 4294967295::bigint", parent_as(:item).parent_key),
      where:
        fragment("?::bigint", held.objid) ==
          fragment("? & 4294967295::bigint", parent_as(:item).parent_key),
      select: 1
    )
  end

  @doc """
  Acquires a scoped lock unless the transaction already owns its exclusive parent.

  A concurrent writer can hold the scoped lock while waiting on this transaction's
  parent lock. In that case the exclusive parent already protects the mutation.
  """
  def acquire_scoped!(lock_key, mode, parent_key) when mode in [:shared, :exclusive] do
    key = normalize_key(lock_key)

    query =
      case mode do
        :shared ->
          from(l in fragment("pg_try_advisory_xact_lock_shared(?::bigint)", ^key),
            select: fragment("?", l)
          )

        :exclusive ->
          from(l in fragment("pg_try_advisory_xact_lock(?::bigint)", ^key),
            select: fragment("?", l)
          )
      end

    if Repo.one!(query) == true or held_exclusively?(parent_key) do
      {:ok, :acquired}
    else
      acquire!(lock_key, mode)
    end
  end

  @doc """
  Takes shared scoped and parent locks, in that order, after locking the owner row.

  A busy scoped lock is returned to the caller so that the usual
  exclusive-parent check and blocking acquisition can run.
  """
  def try_shared_admission(locked_owner, scoped_key, parent_key) do
    scoped_key = normalize_key(scoped_key)
    parent_key = normalize_key(parent_key)

    attempt =
      from(_owner in subquery(locked_owner),
        select: %{held: fragment("pg_try_advisory_xact_lock_shared(?::bigint)", ^scoped_key)}
      )

    # Evaluate the scoped attempt once before touching the parent, including
    # when the scoped key belongs to a concurrent binding writer.
    query =
      from(scope in "scoped_lock_attempt",
        select:
          fragment(
            "CASE WHEN ? THEN pg_advisory_xact_lock_shared(?::bigint)::text IS NOT NULL ELSE FALSE END",
            scope.held,
            ^parent_key
          )
      )
      |> with_cte("scoped_lock_attempt", as: ^attempt, materialized: true)

    case Repo.one(query) do
      true -> {:ok, :acquired}
      false -> {:ok, :scoped_busy}
      nil -> {:error, :lock_owner_missing}
    end
  end

  defp held_exclusively?(key) do
    <<class_id::32, object_id::32>> = <<normalize_key(key)::signed-64>>

    Repo.exists?(
      from(l in "pg_locks",
        where: l.pid == fragment("pg_backend_pid()") and l.locktype == "advisory",
        where: l.granted and l.mode == "ExclusiveLock" and l.objsubid == 1,
        where: fragment("?::bigint", l.classid) == type(^class_id, :integer),
        where: fragment("?::bigint", l.objid) == type(^object_id, :integer)
      )
    )
  end

  @doc "Runs a callback in a transaction while holding the normalized advisory lock."
  @spec transact(binary() | integer(), (-> term())) :: {:ok, term()} | {:error, term()}
  def transact(lock_key, fun)
      when (is_integer(lock_key) or is_binary(lock_key)) and is_function(fun, 0) do
    Repo.transaction(fn ->
      acquire!(lock_key)
      fun.()
    end)
  end

  defp normalize_key(lock_key) when is_integer(lock_key), do: lock_key

  defp normalize_key(lock_key) when is_binary(lock_key) do
    <<key::signed-64, _::binary>> = :crypto.hash(:sha256, lock_key)
    key
  end
end
