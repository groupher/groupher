defmodule GroupherServer.Observer.Mcp.Model.FeedbackQuota do
  @moduledoc """
  对可信反馈主体按 UTC 小时计数。

      内部主体摘要 -> FeedbackQuota 行锁 -> 并发提交上限
  """
  use Ecto.Schema

  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.observer()
  @primary_key false

  schema "mcp_feedback_quotas" do
    field(:environment, :string, primary_key: true)
    field(:subject, :string, primary_key: true)
    field(:window_start, :utc_datetime)
    field(:used, :integer)
  end
end
