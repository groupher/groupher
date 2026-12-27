defmodule GroupherServer.CMS.Interactions.Model.NoticeOrigin do
  @moduledoc """
  互动站内通知的原发生身份，独立于传输事件的保留期。

      原 Fact -> 发生和连续范围 -> 原撤销或脱敏终局
  """

  use Ecto.Schema

  @schema_prefix "cms"
  @primary_key {:fact_ref, :string, autogenerate: false}
  schema "interaction_notice_origins" do
    field(:event_id, Ecto.UUID)
    field(:operation_ref, Ecto.UUID)
    field(:occurred_at, :utc_datetime)
    field(:actor_id, :integer)
    field(:recipient_id, :integer)
    field(:type, Ecto.Enum, values: [:upvote, :collect])
    field(:target_type, Ecto.Enum, values: [:article, :comment])
    field(:stable_target_ref, :string)
    field(:article_ref, Ecto.UUID)
    field(:thread, :string)
    field(:scope_type, Ecto.Enum, values: [:binding, :shared])
    field(:scope_ref, :integer)
    field(:binding_ref, :integer)
    field(:community_id, :integer)
    field(:removed_at, :utc_datetime)
    field(:remove_event_id, Ecto.UUID)
    field(:erased_at, :utc_datetime)
    timestamps(type: :utc_datetime)
  end
end
