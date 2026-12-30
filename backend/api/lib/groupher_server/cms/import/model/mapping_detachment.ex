defmodule GroupherServer.CMS.Import.Model.MappingDetachment do
  @moduledoc """
  每条历史映射至多一次人工解除，保留证据与回执。

      人工核验 -> 记录解除理由与证据 -> 原命令重放回执
  """

  use Ecto.Schema

  @schema_prefix "cms"
  @primary_key {:legacy_mapping_id, :id, autogenerate: false}
  schema "import_mapping_detachments" do
    field(:community_id, :integer)
    field(:collection_id, Ecto.UUID)
    field(:actor_id, :integer)
    field(:command_id, Ecto.UUID)
    field(:evidence_digest, :string)
    field(:evidence, :map)
    field(:reason, :string)
    timestamps(type: :utc_datetime, updated_at: false)
  end
end
