defmodule GroupherServer.CMS.Model.PostPublication do
  @moduledoc """
  首次合法公开时冻结的 Post、绑定实例、选版与规则边界。

      首发事务 -> PostPublication -> 原范围复核
  """
  use Ecto.Schema

  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.cms()
  @primary_key {:occurrence_ref, Ecto.UUID, autogenerate: false}
  schema "post_publications" do
    field(:target_ref, Ecto.UUID)
    field(:scope_ref, :integer)
    field(:physical_binding_id, :integer)
    field(:community_id, :integer)
    field(:community_ref, :string)
    field(:author_id, :integer)
    field(:selection_ref, Ecto.UUID)
    field(:selection_operation_ref, Ecto.UUID)
    field(:published_at, :utc_datetime)
    field(:occurred_at, :utc_datetime)
    field(:operation_ref, Ecto.UUID)
    field(:suboperation_ref, :string)
    field(:article_lifecycle_version, :integer)
    field(:community_lifecycle_version, :integer)
    field(:rule_boundary, :integer)
    field(:private_boundary, :integer)
    field(:post_generation, :integer)
    field(:post_enabled_from_boundary, :integer)
  end
end
