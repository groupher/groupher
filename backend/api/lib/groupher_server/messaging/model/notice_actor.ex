defmodule GroupherServer.Messaging.Model.NoticeActor do
  @moduledoc """
  记录分组互动通知中的独立成员身份，通知公开头像只保存固定数量。

      Notice -> distinct actor -> bounded public preview
  """
  use Ecto.Schema
  alias Helper.Constant.DBPrefix
  @schema_prefix DBPrefix.messaging()
  schema "notice_actors" do
    field(:notice_id, :integer)
    field(:user_id, :integer)
    timestamps(type: :utc_datetime)
  end
end
