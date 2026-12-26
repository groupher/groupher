defmodule GroupherServer.Accounts.Fans.Fact do
  @moduledoc """
  关注变更的事务事实。使用实际插入或删除的反向关系行固定身份。

      UserFollower + 操作引用 -> 发生时间与双方 -> 单一投递入口
  """

  alias GroupherServer.{Accounts, EventHub}
  alias Accounts.Model.UserFollower
  alias EventHub.Meta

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
end
