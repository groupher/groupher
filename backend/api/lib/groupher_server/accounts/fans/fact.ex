defmodule GroupherServer.Accounts.Fans.Fact do
  @moduledoc """
  关注变更的事务事实。使用实际插入或删除的反向关系行固定身份。

      UserFollower + 操作引用 -> 发生时间与双方 -> 单一投递入口
  """

  use GroupherServer.EventHub

  alias GroupherServer.{Accounts, EventHub, Repo}
  alias Accounts.Model.UserFollower
  alias EventHub.{Meta, Model}

  event(:user_followed,
    required: [:actor, :recipient, :relation_ref, :created],
    identity: [:relation_ref],
    compare: [:actor, :recipient, :created],
    validator: :valid?
  )

  event(:user_unfollowed,
    required: [:actor, :recipient, :relation_ref, :created],
    identity: [:relation_ref],
    compare: [:actor, :recipient, :created],
    validator: :valid?
  )

  @doc "核对原关系身份及创建时间的编码。"
  def valid?(data) do
    Enum.all?(
      [data.actor, data.recipient, data.relation_ref],
      &(&1 in 1..9_223_372_036_854_775_807)
    ) and
      data.actor != data.recipient and data.created in 1..253_402_300_799
  end

  @enforce_keys [:type, :payload, :meta]
  defstruct @enforce_keys

  @type t :: %__MODULE__{
          type: :user_followed | :user_unfollowed,
          payload: %{
            actor: pos_integer(),
            recipient: pos_integer(),
            relation_ref: pos_integer(),
            created: integer()
          },
          meta: Meta.t()
        }

  @doc """
  保留首次关系时间。取消的发生时间取本次删除后的 UTC 整秒。

  ## Examples

      Accounts.Fans.Fact.capture(:user_unfollowed, deleted_follower, operation_ref)
  """
  @spec capture(:user_followed | :user_unfollowed, UserFollower.t(), Ecto.UUID.t()) ::
          {:ok, t()} | {:error, term()}
  def capture(type, %UserFollower{} = row, operation_ref)
      when type in [:user_followed, :user_unfollowed] and row.id in 1..9_223_372_036_854_775_807 and
             row.follower_id in 1..9_223_372_036_854_775_807 and
             row.user_id in 1..9_223_372_036_854_775_807 and row.user_id != row.follower_id do
    with {:ok, operation} <- Ecto.UUID.cast(operation_ref),
         %DateTime{time_zone: "Etc/UTC", microsecond: {0, _}} = created <- row.inserted_at do
      payload = %{
        actor: row.follower_id,
        recipient: row.user_id,
        relation_ref: row.id,
        created: DateTime.to_unix(created)
      }

      occurred_at = if type == :user_followed, do: created, else: DateTime.utc_now(:second)
      meta = %Meta{operation_ref: operation, occurred_at: occurred_at}
      {:ok, %__MODULE__{type: type, payload: payload, meta: meta}}
    else
      _ -> {:error, :invalid_follow_fact}
    end
  end

  def capture(_, _, _), do: {:error, :invalid_follow_fact}
  @doc "按静态合同重验原始事件和实际路由。"
  def verify(%Model.Event{type: type} = source)
      when type in ["user_followed", "user_unfollowed"] do
    {local, dispatched} = EventHub.follow_basis!()

    case EventHub.verify_source(local, source) do
      {:ok, _} = verified -> verified
      {:error, :invalid_source} -> EventHub.verify_source(dispatched, source)
    end
  end

  def verify(_), do: {:error, :invalid_source}
  @doc "按不可复用的关系实例查找事件。"
  def source(type, key) do
    case Repo.get_by(Model.Event, type: type, business_key: key) do
      nil ->
        nil

      record ->
        case verify(record) do
          {:ok, event} -> event
          {:error, _} -> :invalid
        end
    end
  end

  @doc "拒绝在无法证明原创建事实时登记撤销。"
  def verify_origin(%__MODULE__{type: :user_followed}), do: {:ok, :verified}

  def verify_origin(%__MODULE__{type: :user_unfollowed, payload: data, meta: meta}) do
    with %EventHub.Event{payload: ^data} = original <-
           source("user_followed", Jason.encode!([data.relation_ref])),
         true <- DateTime.to_unix(original.meta.occurred_at) == data.created,
         true <- DateTime.compare(meta.occurred_at, original.meta.occurred_at) != :lt do
      {:ok, :verified}
    else
      _ -> {:error, :invalid_follow_origin}
    end
  end
end
