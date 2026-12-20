defmodule GroupherServer.CMS.Interactions.Model.ConsumerProgress do
  @moduledoc """
  保存目标级消费进度、待办代次与失败令牌。

      CMS.Interactions -> ConsumerProgress -> PostgreSQL
  """

  use Ecto.Schema
  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.cms()

  schema "interaction_consumer_progress" do
    field(:consumer, :string)
    field(:target_type, :string)
    field(:target_ref, :string)
    field(:type, :string)
    field(:emotion, :string)
    field(:scope_ref, :string)
    field(:requested, :integer, default: 0)
    field(:source_revision, :integer, default: 0)
    field(:applied, :integer, default: 0)
    field(:oldest_pending_at, :utc_datetime)
    field(:available_at, :utc_datetime)
    field(:attempts, :integer, default: 0)
    field(:failure_generation, :integer, default: 0)
    field(:failure_reason, :string)
    field(:claim_generation, :integer, default: 0)
    field(:lease_until, :utc_datetime)

    field(:status, Ecto.Enum,
      values: [:pending, :claimed, :failed, :terminated],
      default: :pending
    )

    timestamps(type: :utc_datetime)
  end
end
