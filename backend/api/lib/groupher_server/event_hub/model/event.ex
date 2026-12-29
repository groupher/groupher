defmodule GroupherServer.EventHub.Model.Event do
  @moduledoc """
  通用事实与待派发意图的持久记录。

      事实事务 -> Event -> 待派发扫描
  """

  use Ecto.Schema

  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.default()
  @primary_key {:id, Ecto.UUID, autogenerate: false}

  schema "event_hub_events" do
    field(:type, :string)
    field(:business_key, :string)
    field(:payload_version, :integer)
    field(:payload, :map)
    field(:expected_routes, :map)
    field(:handoff, :map)
    field(:operation_ref, Ecto.UUID)
    field(:suboperation_ref, :string)
    field(:causation_id, Ecto.UUID)
    field(:occurred_at, :utc_datetime)

    field(:dispatch_status, Ecto.Enum,
      values: [:pending, :failed, :dispatched],
      default: :pending
    )

    field(:available_at, :utc_datetime)
    field(:attempts, :integer, default: 0)
    field(:failure_generation, :integer, default: 0)
    field(:last_error_code, :string)
    field(:dispatched_at, :utc_datetime)
    timestamps(type: :utc_datetime)
  end
end
