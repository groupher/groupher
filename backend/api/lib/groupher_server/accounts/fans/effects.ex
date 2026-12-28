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
  alias Accounts.Model
  alias Accounts.Achievements.Commands.Achieve
  alias Accounts.Fans.{Delivery, Fact}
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
        deliver_local(fact)

      {:error, _} = error ->
        error
    end
  end

  defp deliver_local(%Fact{type: :user_unfollowed, payload: data} = fact) do
    case Fact.source("user_followed", Jason.encode!([data.relation_ref])) do
      nil -> {:ok, :no_original_notice}
      _ -> persist_local(fact)
    end
  end

  defp deliver_local(fact), do: persist_local(fact)

  defp persist_local(fact) do
    {registry, _} = EventHub.follow_basis!()

    with {:ok, :verified} <- Fact.verify_origin(fact),
         {:ok, _} <- Messaging.follow_access_changed_in_transaction(fact.type, fact.payload),
         {:ok, event} <- EventHub.persist(registry, fact.type, 1, fact.payload, fact.meta),
         {:ok, _} <-
           Delivery.handle(event, %{item_key: Delivery.target_key(fact.payload.recipient)}),
         {:ok, _} <- EventHub.handoff(registry, event.id, %{}) do
      {:ok, event}
    end
  end

  @doc """
  旧任务只带双方身份，保留明确失败供核对原关系。

  ## Examples

      Effects.deliver_event(:follow, recipient_id, actor_id)
  """
  def deliver_event(type, _recipient, _actor) when type in [:follow, :undo_follow] do
    case EventHub.live_registry(:follow) do
      {:ok, _} -> {:error, :follow_legacy_disabled}
      {:error, :event_hub_disabled} -> {:error, :follow_origin_unverified}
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
