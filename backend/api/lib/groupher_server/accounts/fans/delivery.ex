defmodule GroupherServer.Accounts.Fans.Delivery do
  @moduledoc """
  点名收件人，核对原创建和撤销凭据后在领取事务内更新通知。

      关注原事件 -> 收件人工作项 -> 领取事务 -> Messaging
  """
  use GroupherServer.EventHub, key: :follow_notice
  import Ecto.Query
  alias GroupherServer.{Accounts, EventHub, Messaging, Repo}
  alias Accounts.Model.UserFollower
  alias Accounts.Fans.Fact
  listen([:user_followed, :user_unfollowed])

  @doc """
  从原事件生成唯一收件人工作项。

  ## Examples

      Delivery.work_keys(%{payload: %{recipient: 42}})
      # => [{:target, {:user, [42]}}]
  """
  @impl true
  def work_keys(event), do: [{:target, {:user, [event.payload.recipient]}}]

  @doc """
  在已领取的事务中核验工作项并交付原关系事实。

  ## Examples

      Delivery.handle(event, %{item_key: Delivery.target_key(event.payload.recipient)})
  """
  @impl true
  def handle(event, meta) do
    with true <- meta.item_key == target_key(event.payload.recipient),
         {:ok, {fact, original}} <- authorize(event.type, event.payload),
         {:ok, _} <- Messaging.record_follow_fact_in_transaction(fact, original) do
      {:ok, :completed}
    else
      {:error, :superseded} -> {:ok, :completed}
      _ -> {:error, {:failed, :invalid_source}}
    end
  end

  @doc """
  供恢复入口和消费核对同一目标。

  ## Examples

      Delivery.target_key(42)
      # => "[\\"target\\",\\"user\\",[42]]"
  """
  def target_key(recipient), do: Jason.encode!([:target, :user, [recipient]])

  @doc """
  按真实关系和原始撤销证明核验当前资格。由领取或恢复事务调用。

  ## Examples

      Delivery.authorize(:user_followed, event.payload)
  """
  def authorize(type, data) do
    ids = Enum.sort([data.actor, data.recipient])

    users =
      Repo.all(
        from(u in Accounts.Model.User,
          where: u.id in ^ids,
          order_by: u.id,
          lock: "FOR NO KEY UPDATE",
          select: u.id
        )
      )

    row = Repo.get(UserFollower, data.relation_ref)
    key = Jason.encode!([data.relation_ref])
    original = Fact.source("user_followed", key)
    cancellation = Fact.source("user_unfollowed", key)

    fact = %{
      recipient_id: data.recipient,
      actor_id: data.actor,
      source: {:follow, data.relation_ref},
      scope: {:none, 0},
      occurred_at: DateTime.from_unix!(data.created)
    }

    cond do
      users != ids ->
        {:error, :missing_user}

      not match?(%EventHub.Event{payload: ^data}, original) ->
        {:error, :identity_conflict}

      type == :user_unfollowed and not match?(%EventHub.Event{payload: ^data}, cancellation) ->
        {:error, :identity_conflict}

      DateTime.to_unix(original.meta.occurred_at) != data.created ->
        {:error, :identity_conflict}

      type == :user_unfollowed and
          DateTime.compare(cancellation.meta.occurred_at, original.meta.occurred_at) == :lt ->
        {:error, :identity_conflict}

      type == :user_unfollowed and is_nil(row) ->
        {:ok, {Map.put(fact, :proof, :withdrawn), original.payload}}

      type == :user_followed and is_nil(row) and
          match?(%EventHub.Event{payload: ^data}, cancellation) ->
        {:error, :superseded}

      type == :user_followed and not is_nil(row) and is_nil(cancellation) and
        row.follower_id == data.actor and row.user_id == data.recipient and
          DateTime.to_unix(row.inserted_at) == data.created ->
        {:ok, {Map.put(fact, :proof, :confirmed), original.payload}}

      true ->
        {:error, :identity_conflict}
    end
  end
end
