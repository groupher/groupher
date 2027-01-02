defmodule GroupherServer.Messaging.Commands.SendNotice do
  @moduledoc """
  Owns the atomic create-or-merge notification command.

      SendNotice
          -> Notices.Persist
          -> Accounts.batch_mailbox_update_status_in_transaction/1
          -> commit -> Accounts.mailbox_invalidate_users/1
  """

  use GroupherServer.CommandPipeline

  alias GroupherServer.{Accounts, Messaging}
  alias Accounts.Model.User
  alias Messaging.ErrorCat
  alias Messaging.Notices.{Dedup, Persist}

  @pipeline operation: :messaging_send_notice,
            access: :open,
            target: :from_user,
            params: [:attrs]

  direct_pipeline execute_pipeline(attrs, from_user) do
    prepare(fn -> validate(attrs, from_user) end)

    change(fn attrs, _operation_ref ->
      with {:ok, delivery} <- deliver(attrs, from_user),
           {:ok, users} <- Accounts.batch_mailbox_update_status_in_transaction(delivery.user_ids) do
        {:ok, %{result: delivery.result, users: users}}
      end
    end)

    present(fn %{result: notification, users: users} ->
      _ = Accounts.mailbox_invalidate_users(users)
      {:ok, notification}
    end)
  end

  @doc """
  Creates or merges a notification for a recipient.

  ## Examples

      Messaging.Commands.SendNotice.run(attrs, user)
  """
  @spec run(map(), User.t()) :: {:ok, struct() | :already_delivered} | {:error, term()}
  def run(%{type: _action} = attrs, %User{} = from_user) do
    execute_pipeline(attrs, from_user)
  end

  def run(_attrs, _from_user), do: {:error, ErrorCat.invalid_notice_args()}

  @doc """
  持久化通知及送达键，返回受影响收件人；调用者负责同事务邮箱更新及提交后失效。

  ## Examples

      Messaging.Commands.SendNotice.record_in_transaction(notification_attrs, user)
  """
  @spec record_in_transaction(map(), User.t()) :: {:ok, map()} | {:error, term()}
  def record_in_transaction(attrs, %User{} = from_user) do
    with {:ok, attrs} <- validate(attrs, from_user) do
      deliver(attrs, from_user)
    end
  end

  @doc """
  同事务登记同一通知组的可靠送达键和实际成员，并返回待更新邮箱的收件人。

  ## Examples

      Messaging.Commands.SendNotice.record_group_in_transaction(attrs, deliveries)
  """
  def record_group_in_transaction(attrs, deliveries)
      when is_list(deliveries) and deliveries != [] do
    keys = Enum.map(deliveries, & &1.delivery_key)

    with true <- Map.get(attrs, :type) in [:upvote, :collect],
         true <- Enum.all?(keys, &(is_binary(&1) and &1 != "")),
         true <- length(keys) == length(Enum.uniq(keys)),
         true <-
           Enum.all?(
             deliveries,
             &(is_struct(&1.actor, User) and match?({:ok, _}, validate(attrs, &1.actor)))
           ),
         {:ok, claimed} <- Dedup.batch_claim(keys) do
      pending = Enum.filter(deliveries, &MapSet.member?(claimed, &1.delivery_key))

      case pending do
        [] ->
          {:ok, %{result: :already_delivered, user_ids: []}}

        deliveries ->
          with {:ok, notice} <- Persist.upsert_group(attrs, Enum.map(deliveries, & &1.actor)),
               {:ok, :pass} <- Dedup.batch_attach(Enum.map(deliveries, & &1.delivery_key), notice) do
            {:ok, %{result: notice, user_ids: [notice.user_id]}}
          end
      end
    else
      false -> {:error, ErrorCat.invalid_notice_args()}
      {:error, _} = error -> error
    end
  end

  defp validate(attrs, from_user) do
    with %{user_id: user_id} <- attrs,
         true <- Persist.valid?(attrs),
         true <- user_id !== from_user.id do
      {:ok, attrs}
    else
      _ -> {:error, ErrorCat.invalid_notice_args()}
    end
  end

  defp deliver(%{delivery_key: delivery_key} = attrs, from_user)
       when is_binary(delivery_key) and delivery_key != "" do
    case Dedup.claim(delivery_key) do
      {:ok, :claimed} ->
        attrs
        |> Map.delete(:delivery_key)
        |> persist_notification(from_user, delivery_key)

      {:ok, :already_delivered} ->
        {:ok, %{result: :already_delivered, user_ids: []}}
    end
  end

  defp deliver(attrs, from_user) do
    attrs
    |> Map.delete(:delivery_key)
    |> persist_notification(from_user, nil)
  end

  defp persist_notification(attrs, from_user, delivery_key) do
    with {:ok, notification} <- Persist.upsert(attrs, from_user),
         {:ok, :pass} <- maybe_attach_delivery(delivery_key, notification) do
      {:ok, %{result: notification, user_ids: [notification.user_id]}}
    end
  end

  defp maybe_attach_delivery(nil, _notification), do: {:ok, :pass}

  defp maybe_attach_delivery(delivery_key, notification) do
    Dedup.attach(delivery_key, notification)
  end
end
