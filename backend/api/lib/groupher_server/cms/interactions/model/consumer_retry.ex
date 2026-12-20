defmodule GroupherServer.CMS.Interactions.Model.ConsumerRetry do
  @moduledoc """
  保存一次人工重新开放的消费代次及审计原因。

      ConsumerRetry -> stable work identity + failed generation -> PostgreSQL
  """
  use Ecto.Schema
  alias Helper.Constant.DBPrefix
  @schema_prefix DBPrefix.cms()

  schema "interaction_retries" do
    field(:work_kind, :string)
    field(:work_id, :integer)
    field(:generation, :integer)
    field(:consumer, :string)
    field(:target_ref, :string)
    field(:event_ref, Ecto.UUID)
    field(:actor_ref, :integer)
    field(:operation_ref, Ecto.UUID)
    field(:reason, :string)
    timestamps(type: :utc_datetime, updated_at: false)
  end
end
