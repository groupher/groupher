defmodule GroupherServer.CMS.Model.BindingMatchFact do
  @moduledoc """
  绑定实例下按修订记录的隔离标签观察。

      绑定实例 -> 标签变化观察 -> 有界区间核对
  """
  use Ecto.Schema

  @schema_prefix "cms"
  @primary_key false

  schema "binding_match_facts" do
    field(:instance_id, :integer, primary_key: true)
    field(:revision, :integer, primary_key: true)
    field(:operation_ref, Ecto.UUID)
    field(:operation_index, :integer)
    field(:type, :string)
    field(:occurred_at, :utc_datetime)
    field(:snapshot_id, Ecto.UUID)
    field(:tags, {:array, :map})
    field(:event_id, Ecto.UUID)
    field(:actor_id, :integer)
    field(:rule_boundary, :integer)
    field(:post_generation, :integer)
    field(:private_boundary, :integer)
  end
end
