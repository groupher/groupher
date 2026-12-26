defmodule GroupherServer.EventHub.Model.WorkItem do
  @moduledoc """
  独立子项按来源和监听键唯一保存。

      Event -> WorkItem -> 子项确认
  """

  use Ecto.Schema

  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.default()
  @primary_key {:id, Ecto.UUID, autogenerate: false}

  schema "event_hub_work_items" do
    field(:event_id, Ecto.UUID)
    field(:item_key, :string)
    field(:partition, :integer, default: 0)
    field(:completed_at, :utc_datetime)
    field(:listener_key, :string)

    field(:status, Ecto.Enum,
      values: [:pending, :claimed, :failed, :completed],
      default: :pending
    )

    field(:available_at, :utc_datetime)
    field(:lease_until, :utc_datetime)
    field(:claim_generation, :integer, default: 0)
    field(:attempts, :integer, default: 0)
    field(:failure_generation, :integer, default: 0)
    field(:last_error_code, :string)
    timestamps(type: :utc_datetime)
  end
end
