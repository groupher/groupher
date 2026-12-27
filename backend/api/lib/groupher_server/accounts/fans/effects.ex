defmodule GroupherServer.Accounts.Fans.Effects do
  @moduledoc """
  Applies follow side effects after the relationship transaction commits.

      committed follow relationship
          -> achievement update
          -> durable follow event
          -> commit -> best-effort EventHub wake
          -> user cache revalidation
  """

  alias GroupherServer.{Accounts, EventHub, FrontDesk, Jobs, Messaging, Repo}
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
  def enqueue_event(%Fact{} = fact) do
    case EventHub.live_registry(:follow) do
      {:ok, registry} ->
        with {:ok, :verified} <- Fact.verify_origin(fact),
             {:ok, _} <- Messaging.follow_access_changed_in_transaction(fact.type, fact.payload) do
          EventHub.persist(registry, fact.type, 1, fact.payload, fact.meta)
        end

      {:error, :event_hub_disabled} ->
        type = if fact.type == :user_followed, do: :follow, else: :undo_follow
        Jobs.account_event(type, fact.payload.recipient, fact.payload.actor)

      {:error, _} = error ->
        error
    end
  end

  @doc """
  只在明确停用正式范围时，允许按旧入口处置在途关注任务。

  ## Examples

      Effects.deliver_event(:follow, recipient_id, actor_id)
  """
  def deliver_event(type, user_id, from_user_id) when type in [:follow, :undo_follow] do
    with {:error, :event_hub_disabled} <- EventHub.live_registry(:follow),
         {:ok, user} <- FrontDesk.fresh_user(user_id),
         {:ok, from_user} <- FrontDesk.fresh_user(from_user_id) do
      Events.emit(type, %{user: user, from_user: from_user})
    else
      {:ok, _} -> {:error, :follow_legacy_disabled}
      {:error, _} = error -> error
    end
  end

  @doc """
  提交后提示公共补扫并刷新双方资料。外层事务仍未提交时只由定时补扫发现事实。

  ## Examples

      Accounts.Fans.Effects.after_commit([follower, target_user], operation_ref)
  """
  @spec after_commit([User.t()], Ecto.UUID.t()) :: {:ok, :pass}
  def after_commit(users, operation_ref) when is_list(users) do
    if match?({:ok, _}, EventHub.live_registry(:follow)) and
         not Jobs.config_skip_enqueue?() and not Repo.in_transaction?() do
      Jobs.enqueue_best_effort(:event_hub_wake, nil, fn -> Jobs.event_hub_wake(operation_ref) end)
    end

    users
    |> Enum.map(& &1.login)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> FrontDesk.revalidate_users()

    {:ok, :pass}
  end
end
