defmodule GroupherServer.Accounts.Fans.Effects do
  @moduledoc """
  Applies follow side effects after the relationship transaction commits.

      committed follow relationship
          -> achievement update
          -> account event delivery
          -> user cache revalidation
  """

  alias GroupherServer.{Accounts, EventHub, FrontDesk, Messaging}
  alias Accounts.Model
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
  def enqueue_event(%Fact{} = fact) do
    with {:ok, :verified} <- Fact.verify_origin(fact),
         {:ok, _} <- Messaging.follow_access_changed_in_transaction(fact.type, fact.payload) do
      EventHub.persist(EventHub.registry!(), fact.type, 1, fact.payload, fact.meta)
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
