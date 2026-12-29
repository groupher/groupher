defmodule GroupherServer.Subs.Model.Match do
  @moduledoc """
  固定公开 Post、连续绑定、首次公开和站内订阅依据。

      原发布 + 本人条件 -> Match -> 首次交接
  """
  use Ecto.Schema

  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.subs()
  @primary_key {:match_ref, :binary_id, autogenerate: false}

  schema "matches" do
    field(:authorization_type, Ecto.Enum,
      values: [:public_post, :public_post_resource, :public_post_topic]
    )

    field(:condition_option_type, Ecto.Enum,
      values: [
        :post_publication,
        :post_comment,
        :post_solution,
        :post_topic,
        :ticket_activity,
        :doc_release,
        :post_reference
      ]
    )

    field(:topic_snapshot_id, :binary_id)
    field(:topic_revision, :integer)
    field(:topic_evidence, :map)
    field(:community_ref, :string)
    field(:member_id, :integer)
    field(:private_boundary, :integer)
    field(:resource_scope_ref, :integer, default: 0)
    field(:recipient_id, :integer)
    field(:subscription_id, :integer)
    field(:condition_id, :integer)
    field(:scope_ref, :integer)
    field(:target_ref, :binary_id)
    field(:occurrence_ref, :binary_id)
    field(:resource_occurrence, :string)
    field(:selection_ref, :binary_id)
    field(:source_event_id, :binary_id)
    field(:operation_ref, :binary_id)
    field(:occurred_at, :utc_datetime)
    field(:rule_boundary, :integer)
    field(:post_generation, :integer)
    field(:post_enabled_from_boundary, :integer)
    field(:active_period, :integer)
    field(:channel_generation, :integer)
    field(:condition_start, :integer)
    field(:channel_start, :integer)
    field(:subscription_revision, :integer)
  end
end
