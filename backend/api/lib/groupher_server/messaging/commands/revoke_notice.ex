defmodule GroupherServer.Messaging.Commands.RevokeNotice do
  @moduledoc """
  Owns the atomic removal of an actor from grouped notifications.

      RevokeNotice
          -> Notices.Persist
          -> Accounts.batch_mailbox_update_status_in_transaction/1
          -> commit -> Accounts.mailbox_invalidate_users/1
  """

  use GroupherServer.CommandPipeline

  alias GroupherServer.{Accounts, Messaging}
  alias Accounts.Model.User
  alias Messaging.Notices.Persist

  @pipeline operation: :messaging_revoke_notice,
            access: :open,
            target: :from_user,
            params: [:attrs]

  direct_pipeline execute_pipeline(attrs, from_user) do
    prepare(fn -> {:ok, %{notifications: matching_notices(attrs, from_user)}} end)

    change(fn %{notifications: notifications}, _operation_ref ->
      with {:ok, delivery} <- revoke(notifications, from_user),
           {:ok, users} <- Accounts.batch_mailbox_update_status_in_transaction(delivery.user_ids) do
        {:ok, %{users: users}}
      end
    end)

    present(fn %{users: users} ->
      _ = Accounts.mailbox_invalidate_users(users)
      {:ok, :pass}
    end)
  end

  @doc """
  Revokes one actor's contribution from matching grouped notifications.

  ## Examples

      Messaging.Commands.RevokeNotice.run(attrs, user)
  """
  @spec run(map(), User.t()) :: {:ok, :pass} | {:error, term()}
  def run(attrs, %User{} = from_user), do: execute_pipeline(attrs, from_user)

  @doc """
  撤销匹配的通知成员并返回受影响收件人；调用者负责同事务邮箱更新及提交后失效。

  ## Examples

      Messaging.Commands.RevokeNotice.record_in_transaction(notification_attrs, user)
  """
  @spec record_in_transaction(map(), User.t()) :: {:ok, map()} | {:error, term()}
  def record_in_transaction(attrs, %User{} = from_user) do
    attrs |> matching_notices(from_user) |> revoke(from_user)
  end

  defp matching_notices(attrs, from_user) do
    case Persist.find_for_revoke(attrs, from_user) do
      {:error, _reason} -> []
      {:ok, notifications} -> notifications
    end
  end

  defp revoke([], _from_user), do: {:ok, %{result: :pass, user_ids: []}}

  defp revoke(notifications, from_user) do
    with {:ok, :pass} <- Persist.revoke_rows(notifications, from_user) do
      {:ok, %{result: :pass, user_ids: Enum.map(notifications, & &1.user_id)}}
    end
  end
end
