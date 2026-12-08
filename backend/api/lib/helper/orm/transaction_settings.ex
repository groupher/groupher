defmodule Helper.ORM.TransactionSettings do
  @moduledoc """
  Owns transaction-local PostgreSQL timeout settings.

      transaction owner
          -> TransactionSettings.configure!/2
          -> set_config(..., true)
          -> current transaction connection

  The `true` transaction-local flag is intentional: settings must not leak to
  a pooled connection after the owner transaction completes.
  """

  alias GroupherServer.Repo

  @doc "Sets statement and lock timeout values for the current transaction."
  @spec configure!(pos_integer(), pos_integer()) :: {:ok, :configured}
  def configure!(statement_timeout_ms, lock_timeout_ms)
      when is_integer(statement_timeout_ms) and statement_timeout_ms > 0 and
             is_integer(lock_timeout_ms) and lock_timeout_ms > 0 do
    Repo.query!(
      "SELECT set_config('statement_timeout', $1, true), set_config('lock_timeout', $2, true)",
      ["#{statement_timeout_ms}ms", "#{lock_timeout_ms}ms"]
    )

    {:ok, :configured}
  end

  @doc "Changes only the statement timeout after the receipt claim."
  def statement_timeout!(milliseconds) when is_integer(milliseconds) and milliseconds > 0 do
    Repo.query!("SELECT set_config('statement_timeout', $1, true)", ["#{milliseconds}ms"])
    {:ok, :configured}
  end
end
