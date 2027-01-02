defmodule GroupherServer.Messaging.Notices.Dedup do
  @moduledoc """
  Claims stable delivery keys before a retryable effect creates a notice.

      durable effect -> delivery key claim -> grouped notice -> attach row

  The claim and notification write share the caller transaction, so a failed
  delivery rolls both back and a retry cannot create a second notice.
  """

  use Ecto.Schema

  import Ecto.Query

  alias GroupherServer.{Messaging, Repo}
  alias Messaging.Model.Notice

  @schema_prefix "messaging"

  schema "notice_dedup" do
    field(:delivery_key, :string)
    belongs_to(:notice, Notice, foreign_key: :notice_id)
    timestamps(type: :utc_datetime, updated_at: false)
  end

  @doc """
  Claims a delivery key, returning whether this transaction owns delivery.

  ## Examples

      Dedup.claim("admin-request:community_admin:id:1:created:recipient")
  """
  @spec claim(String.t()) :: {:ok, :claimed | :already_delivered}
  def claim(delivery_key) when is_binary(delivery_key) and delivery_key != "" do
    now = DateTime.utc_now(:second)

    case Repo.insert_all(
           __MODULE__,
           [%{delivery_key: delivery_key, inserted_at: now}],
           on_conflict: :nothing,
           conflict_target: [:delivery_key]
         ) do
      {1, _} -> {:ok, :claimed}
      {0, _} -> {:ok, :already_delivered}
    end
  end

  @doc """
  集合领取同组可靠送达键，仅返回本事务新领取的键。

  ## Examples

      Dedup.batch_claim(["interaction:event-1:notification", "interaction:event-2:notification"])
  """
  def batch_claim(keys) when is_list(keys) do
    now = DateTime.utc_now(:second)
    rows = Enum.map(keys, &%{delivery_key: &1, inserted_at: now})

    {_count, claimed} =
      Repo.insert_all(__MODULE__, rows,
        on_conflict: :nothing,
        conflict_target: [:delivery_key],
        returning: [:delivery_key]
      )

    {:ok, MapSet.new(claimed, & &1.delivery_key)}
  end

  @doc """
  Associates the claimed key with the grouped notice row.

  ## Examples

      Dedup.attach(delivery_key, notice)
  """
  @spec attach(String.t(), Notice.t()) :: {:ok, :pass} | {:error, term()}
  def attach(delivery_key, %Notice{id: notice_id}) do
    case Repo.update_all(
           from(delivery in __MODULE__, where: delivery.delivery_key == ^delivery_key),
           set: [notice_id: notice_id]
         ) do
      {1, _} -> {:ok, :pass}
      _ -> {:error, :notice_dedup_not_claimed}
    end
  end

  @doc """
  将同组已领取的可靠送达键集合关联到实际通知。

  ## Examples

      Dedup.batch_attach(delivery_keys, notice)
  """
  def batch_attach(keys, %Notice{id: notice_id}) do
    {count, _} =
      Repo.update_all(
        from(delivery in __MODULE__, where: delivery.delivery_key in ^keys),
        set: [notice_id: notice_id]
      )

    if count == length(keys), do: {:ok, :pass}, else: {:error, :notice_dedup_not_claimed}
  end
end
