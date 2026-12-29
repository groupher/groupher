defmodule GroupherServer.Accounts.Mailbox do
  @moduledoc """
  维护仍由旧通知写入链使用的未读投影和缓存失效。

  用户摘要和阅读状态由 Accounts.Inbox 委托 Messaging 处理。

      Messaging rows
          |
          v
      Accounts.Mailbox.Workflow
          |
          +--> Mailbox.Projection
          +--> Mailbox.Effects
  """

  alias __MODULE__.{Effects, Projection, Workflow}
  alias GroupherServer.Accounts

  alias Accounts.Model.User

  @doc """
  Rebuilds and persists one user's mailbox counters.

  ## Examples

      Accounts.Mailbox.update_status(user.id)
  """
  @spec update_status(term()) :: {:ok, User.t()} | {:error, term()}
  def update_status(user_id), do: Workflow.sync_one(user_id)

  @doc """
  Rebuilds mailbox counters for all distinct user IDs and invalidates caches after commit.

  ## Examples

      Accounts.Mailbox.update_status_many([user.id, another_user.id])
  """
  @spec update_status_many([term()]) :: {:ok, :pass} | {:error, term()}
  def update_status_many(user_ids) when is_list(user_ids), do: Workflow.sync_many(user_ids)

  @doc """
  Rebuilds mailbox counters inside a caller-owned transaction.

  This is the explicit cross-context projection primitive used by Messaging
  Commands. It performs database work only; the caller owns commit and must
  invoke `invalidate_users/1` after commit.

  ## Examples

      Accounts.Mailbox.update_status_many_in_transaction([user.id])
  """
  @spec update_status_many_in_transaction([term()]) :: {:ok, [User.t()]} | {:error, term()}
  def update_status_many_in_transaction(user_ids) when is_list(user_ids) do
    Projection.sync_many_in_transaction(user_ids)
  end

  @doc """
  Invalidates cached FrontDesk users after a mailbox transaction commits.

  ## Examples

      Accounts.Mailbox.invalidate_users([user])
  """
  @spec invalidate_users([User.t()]) :: {:ok, :pass}
  def invalidate_users(users) when is_list(users), do: Effects.invalidate_users(users)
end
