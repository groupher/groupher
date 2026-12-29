defmodule GroupherServer.Accounts.InteractionIdentity do
  @moduledoc """
  Accounts owns the permanent retirement of a user's Interaction identity.

      Accounts -> Analysis / CMS identity detachment -> Messaging cleanup
      -> commit -> invalidate affected mailbox caches

  The account row and physical-delete guard remain in place for non-interaction
  ownership and authored-content contracts.
  """

  alias GroupherServer.{Accounts, Analysis, Messaging, Repo}
  alias Accounts.{Mailbox, Model.User}

  @doc """
  永久脱离该账号的互动身份并清理已经送达的互动通知。

  ## Examples

      Accounts.InteractionIdentity.retire(user.id)
  """
  def retire(user_id) when is_integer(user_id) do
    result =
      Repo.transact_result(fn ->
        with {:ok, :pass} <- Analysis.detach_interaction_identity(user_id),
             %User{} = actor <- Repo.get(User, user_id),
             {:ok, recipients} <- Messaging.detach_interaction_actor(actor),
             {:ok, users} <- Mailbox.update_status_many_in_transaction(recipients) do
          {:ok, [actor | users]}
        else
          nil -> {:error, :interaction_actor_not_found}
          {:error, _} = error -> error
        end
      end)

    with {:ok, users} <- result do
      Mailbox.invalidate_users(users)
    end
  end
end
