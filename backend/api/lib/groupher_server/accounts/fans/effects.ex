defmodule GroupherServer.Accounts.Fans.Effects do
  @moduledoc """
  Applies follow side effects after the relationship transaction commits.

      committed follow relationship
          -> achievement update
          -> account event delivery
          -> user cache revalidation
  """

  alias GroupherServer.{Accounts, FrontDesk, Jobs}
  alias Accounts.{Events, Model}
  alias Accounts.Achievements.Commands.Achieve
  alias Accounts.Fans.Fact
  alias Helper.ORM.AdvisoryLock
  alias Model.User

  @doc """
  Records the follow achievement inside the command's transaction boundary.

  ## Examples

      Accounts.Fans.Effects.record_achievement(target_user, :inc)
  """
  @spec record_achievement(User.t(), :inc | :dec) :: {:ok, term()} | {:error, term()}
  def record_achievement(%User{} = target_user, operation) do
    with {:ok, :acquired} <- AdvisoryLock.acquire!("achievement:user:#{target_user.id}") do
      Achieve.apply_in_transaction(%User{id: target_user.id}, operation, :follow)
    end
  end

  @doc """
  从本次关系事实登记唯一的账户通知任务。

  ## Examples

      Accounts.Fans.Effects.enqueue_event(fact)
  """
  @spec enqueue_event(Fact.t()) :: {:ok, term()} | {:error, term()}
  def enqueue_event(%Fact{type: :user_followed, payload: payload}) do
    Jobs.account_event(:follow, payload.recipient, payload.actor)
  end

  def enqueue_event(%Fact{type: :user_unfollowed, payload: payload}) do
    Jobs.account_event(:undo_follow, payload.recipient, payload.actor)
  end

  @doc """
  Reloads both Users and delivers one typed account event.

  ## Examples

      Effects.deliver_event(:follow, user_id, follower_id)
  """
  def deliver_event(type, user_id, from_user_id) when type in [:follow, :undo_follow] do
    with {:ok, user} <- FrontDesk.fresh_user(user_id),
         {:ok, from_user} <- FrontDesk.fresh_user(from_user_id) do
      Events.emit(type, %{user: user, from_user: from_user})
    end
  end

  @doc """
  Revalidates both users after a follow transaction commits.

  ## Examples

      Accounts.Fans.Effects.revalidate_users([follower, target_user])
  """
  @spec revalidate_users([User.t()]) :: {:ok, :pass}
  def revalidate_users(users) when is_list(users) do
    users
    |> Enum.map(& &1.login)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> FrontDesk.revalidate_users()

    {:ok, :pass}
  end
end
