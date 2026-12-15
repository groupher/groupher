defmodule GroupherServer.Observer.Mcp.Model.Feedback do
  @moduledoc """
  保存可关联托管调用的固定类别反馈。

      反馈引用验证 -> Feedback -> 平台 Feedback 分页
  """
  use Ecto.Schema

  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.observer()
  @primary_key false

  schema "mcp_feedbacks" do
    field(:call_id, :binary_id, primary_key: true)
    field(:category, :string, primary_key: true)
    field(:inserted_at, :utc_datetime_usec)
  end
end
