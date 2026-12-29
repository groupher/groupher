defmodule GroupherServer.EventHub.Model.Recovery do
  @moduledoc """
  人工重投审计凭据。一次操作与一个失败代次分别唯一。

      受控发起人 -> 失败工作及代次 -> 持久凭据
  """

  use Ecto.Schema

  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.default()
  @primary_key {:id, Ecto.UUID, autogenerate: true}

  schema "event_hub_recoveries" do
    field(:operation_ref, Ecto.UUID)
    field(:work_type, Ecto.Enum, values: [:event, :work_item, :progress])
    field(:work_id, Ecto.UUID)
    field(:failure_generation, :integer)
    field(:listener_key, :string)
    field(:actor_type, Ecto.Enum, values: [:platform, :owner])
    field(:actor_ref, :string)
    field(:reason_code, :string)
    field(:previous_error_code, :string)
    field(:previous_attempts, :integer)
    field(:previous_claim_generation, :integer)
    timestamps(type: :utc_datetime, updated_at: false)
  end
end
