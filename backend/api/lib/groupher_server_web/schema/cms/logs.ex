defmodule GroupherServerWeb.Schema.CMS.Logs do
  @moduledoc """
  社区日志的筛选与返回类型。

      Dash -> GraphQL Logger 类型 -> CMS.logs_read
  """
  use Absinthe.Schema.Notation

  input_object :community_log_filter do
    field(:login, :string)
    field(:ticket_id, :id)
    @desc "诊断组件：command 或 ticket_projection。"
    field(:component, :string)
    @desc "日志级别：info、warning 或 error。"
    field(:level, :string)
    field(:http_request_id, :string)
    field(:operation_ref, :id)
    field(:job_id, :integer)
    field(:after, :datetime)
    field(:before, :datetime)
  end

  object :community_log_input do
    field(:change_id, :integer)
    field(:ticket_id, :id)
    field(:operation_ref, :id)
  end

  object :community_log do
    field(:related_events, list_of(:community_log))
    field(:inputs, list_of(:community_log_input))
    field(:event_id, non_null(:id))
    field(:occurred_at, non_null(:datetime))
    field(:component, non_null(:string))
    field(:event, non_null(:string))
    field(:level, non_null(:string))
    field(:outcome, non_null(:string))
    field(:http_request_id, :string)
    field(:operation_ref, :id)
    field(:job_id, :integer)
    field(:attempt, :integer)
    field(:phase, :string)
    field(:duration_ms, :integer)
    field(:error_code, :string)
  end

  object :community_logs do
    field(:retained_after, non_null(:datetime))
    field(:entries, non_null(list_of(non_null(:community_log))))
    field(:has_next_page, non_null(:boolean))
    field(:end_cursor, :string)
  end

  object :community_log_stats do
    field(:retained_after, non_null(:datetime))
    field(:buckets, non_null(list_of(non_null(:community_log_bucket))))
  end

  object :community_log_bucket do
    field(:day, non_null(:date))
    field(:info, non_null(:integer))
    field(:warning, non_null(:integer))
    field(:error, non_null(:integer))
  end
end
