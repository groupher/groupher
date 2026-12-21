defmodule GroupherServer.CMS.Interactions.Model.InteractionEvent do
  @moduledoc """
  有效互动变化的可靠 Outbox 来源，与 Fact 和 Receipt 同事务登记。

      CMS.Interactions -> InteractionEvent -> PostgreSQL
  """

  use Ecto.Schema
  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.cms()
  @primary_key {:id, Ecto.UUID, autogenerate: [version: 7, precision: :monotonic]}
  @required ~w(operation_ref suboperation_ref target_type stable_target_ref article_thread type emotion action fact_ref rule_version occurred_at payload_version available_at)a
  @optional ~w(article_ref binding_ref community_ref identity_ref author_user_ref participant_ref identity_erased_at wakeup_pending)a

  schema "interaction_events" do
    field(:operation_ref, Ecto.UUID)
    field(:suboperation_ref, :string)
    field(:target_type, Ecto.Enum, values: [:article, :comment])
    field(:stable_target_ref, :string)
    field(:article_thread, :string)
    field(:article_ref, Ecto.UUID)
    field(:binding_ref, :integer)
    field(:community_ref, :integer)
    field(:type, Ecto.Enum, values: [:upvote, :collect, :emotion, :maintenance])
    field(:emotion, :string)
    field(:action, Ecto.Enum, values: [:add, :remove, :reconcile, :terminate])
    field(:fact_ref, :string)
    field(:identity_ref, :integer)
    field(:author_user_ref, :integer)
    field(:participant_ref, Ecto.UUID)
    field(:rule_version, :integer)
    field(:identity_erased_at, :utc_datetime)
    field(:occurred_at, :utc_datetime)
    field(:payload_version, :integer)
    field(:wakeup_pending, :boolean, default: true)
    field(:available_at, :utc_datetime)
    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(event, attrs) do
    event
    |> Ecto.Changeset.cast(attrs, @required ++ @optional)
    |> Ecto.Changeset.validate_required(@required)
    |> Ecto.Changeset.unique_constraint([:operation_ref, :suboperation_ref])
    |> Ecto.Changeset.check_constraint(:type, name: :interaction_event_type_check)
    |> Ecto.Changeset.check_constraint(:emotion, name: :interaction_event_dimension_check)
  end
end
