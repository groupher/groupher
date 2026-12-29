defmodule GroupherServer.CMS.Model.Mentions.Receipt do
  @moduledoc """
  直接提及的原发生及终局凭据。每个连续实例在独立触发范围内只关联一次。

      连续实例与原发生 -> Receipt -> 终局凭据
  """

  use Ecto.Schema

  @schema_prefix "cms"
  @primary_key false

  schema "mention_receipts" do
    field(:instance_id, Ecto.UUID, primary_key: true)
    field(:scope_type, Ecto.Enum, values: [:binding, :shared], primary_key: true)
    field(:scope_ref, :integer, primary_key: true)
    field(:source_type, Ecto.Enum, values: [:post, :blog, :changelog, :doc, :comment])
    field(:source_ref, :string)
    field(:recipient_id, :id)
    field(:occurrence_type, Ecto.Enum, values: [:publication, :edit, :comment])
    field(:occurrence_ref, :string)
    field(:selection_ref, :string)
    field(:occurred_at, :utc_datetime)
    field(:revoked_at, :utc_datetime)
    field(:withdrawn_at, :utc_datetime)
    timestamps(type: :utc_datetime)
  end
end
