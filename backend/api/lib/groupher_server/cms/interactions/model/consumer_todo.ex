defmodule GroupherServer.CMS.Interactions.Model.ConsumerTodo do
  @moduledoc """
  保存消费者实际接收的逐事件工作，按事件与子项唯一确认。

      CMS.Interactions -> ConsumerTodo -> PostgreSQL
  """

  use Ecto.Schema
  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.cms()

  schema "interaction_todos" do
    field(:event_id, Ecto.UUID)
    field(:consumer, :string)
    field(:subitem_ref, :string)
    field(:partition, :integer, default: 0)
    field(:target_type, :string)
    field(:target_ref, :string)
    field(:type, :string)
    field(:emotion, :string)
    field(:scope_ref, :string)

    field(:status, Ecto.Enum,
      values: [:pending, :claimed, :done, :failed, :terminated],
      default: :pending
    )

    field(:available_at, :utc_datetime)
    field(:attempts, :integer, default: 0)
    field(:generation, :integer, default: 0)
    field(:lease_until, :utc_datetime)
    field(:failure_reason, :string)
    field(:completed_at, :utc_datetime)
    timestamps(type: :utc_datetime)
  end
end
