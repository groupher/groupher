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
