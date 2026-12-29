defmodule GroupherServer.Subs.Model.Condition do
  @moduledoc """
  本人选项和连续生效区间。暂停不销毁条件。

      本人关系 -> Condition -> 连续区间
  """

  use Ecto.Schema

  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.subs()
  @primary_key {:id, :id, autogenerate: true}

  schema "conditions" do
    field(:subscription_id, :integer)
    field(:target_ref, :binary_id)
    field(:community_ref, :string)
    field(:resource_scope_ref, :integer, default: 0)

    field(:option_type, Ecto.Enum,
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

    field(:topic_query, :map)
    field(:topic_digest, :binary)
    field(:topic_semantics, :string)
    field(:topic_disabled_at, :utc_datetime)
    field(:started_at_boundary, :integer)
    field(:ended_at_boundary, :integer)
    field(:paused, :boolean, default: false)
    field(:active_period, :integer)
    field(:active_from_boundary, :integer)
  end
end
