defmodule GroupherServer.Subs.Model.Subscription do
  @moduledoc """
  本人社区关系实例。取消后保留原身份。

      本人选择 -> Subscription -> 原关系身份和修订
  """

  use Ecto.Schema

  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.subs()
  @primary_key {:id, :id, autogenerate: true}

  schema "subscriptions" do
    field(:community_ref, :string)
    field(:resource_scope_ref, :integer, default: 0)
    field(:user_id, :integer)

    field(:option_type, Ecto.Enum,
      values: [
        :post_publication,
        :post_comment,
        :post_solution,
        :post_topic,
        :ticket_activity,
        :doc_release,
        :post_reference
      ],
      default: :post_publication
    )

    field(:revision, :integer)
    field(:started_at_boundary, :integer)
    field(:cancelled_at_boundary, :integer)
  end
end
