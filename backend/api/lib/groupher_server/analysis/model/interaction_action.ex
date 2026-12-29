defmodule GroupherServer.Analysis.Model.InteractionAction do
  @moduledoc """
  可靠动作账本，事件身份只允许入账一次。

      Analysis -> InteractionAction -> PostgreSQL
  """

  use Ecto.Schema
  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.cms()
  @primary_key {:event_id, Ecto.UUID, autogenerate: false}
  schema "analysis_interaction_actions" do
    field(:operation_ref, Ecto.UUID)
    field(:suboperation_ref, :string)
    field(:article_id, Ecto.UUID)
    field(:article_thread, :string)
    field(:target_type, :string)
    field(:target_ref, :string)
    field(:binding_ref, :integer)
    field(:community_ref, :integer)
    field(:type, :string)
    field(:emotion, :string)
    field(:action, :string)
    field(:fact_ref, :string)
    field(:participant_key, Ecto.UUID)
    field(:rule_version, :integer)
    field(:occurred_at, :utc_datetime)
    field(:aggregated_at, :utc_datetime)
    timestamps(type: :utc_datetime)
  end
end
