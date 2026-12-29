defmodule GroupherServer.CMS.Model.WidgetItemDecision do
  @moduledoc """
  Append-only moderation history for an item in one Widget submission.

  管理员命令 -> WidgetItemDecision -> 条目读取过滤
  """
  use Ecto.Schema
  @schema_prefix "cms"
  schema "widget_item_decisions" do
    belongs_to(:submission, GroupherServer.CMS.Model.WidgetSubmission)
    belongs_to(:actor, GroupherServer.Accounts.Model.User)
    field(:item_type, Ecto.Enum, values: [:annotation, :attachment])
    field(:item_key, :string)
    field(:command_id, Ecto.UUID)
    field(:removed, :boolean)
    timestamps(type: :utc_datetime, updated_at: false)
  end
end
