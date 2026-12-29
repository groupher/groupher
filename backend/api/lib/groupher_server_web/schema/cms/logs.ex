defmodule GroupherServerWeb.Schema.CMS.Logs do
  @moduledoc """
  社区日志的筛选与返回类型。

      Dash -> GraphQL Logger 类型 -> CMS.logs_read
  """
  use Absinthe.Schema.Notation

  input_object :community_log_filter do
    field(:event_id, :id)
    field(:ingested_before, :datetime)
    field(:periods, :monitor_periods)
    field(:login, :string)
    field(:ticket_id, :id)
    @desc "诊断组件：command 或 ticket_projection。"
    field(:component, :string)
    @desc "日志级别：info、warning 或 error。"
    field(:level, :string)
    field(:request_id, :string)
    field(:operation_ref, :id)
    field(:job_id, :integer)
    field(:after, :datetime)
    field(:before, :datetime)
  end

  object :community_log_input do
    field(:change_id, :integer)
    field(:ticket_id, :id)
    field(:operation_ref, :id)
    field(:current_status, :string)
  end

  object :community_log do
    field(:related_events, list_of(:community_log))
    field(:inputs, list_of(:community_log_input))
    field(:event_id, non_null(:id))
    field(:community_id, :id)
    field(:occurred_at, non_null(:datetime))
    field(:component, non_null(:string))
    field(:event, non_null(:string))
    field(:level, non_null(:string))
    field(:outcome, non_null(:string))
    field(:request_id, :string)
    field(:operation_ref, :id)
    field(:job_id, :integer)
    field(:attempt, :integer)
    field(:phase, :string)
    field(:duration_ms, :integer)
    field(:error_code, :string)
    field(:detected_status, :string)
    field(:current_status, :string)
    field(:rechecked_at, :datetime)
  end

  object :community_logs do
    field(:groups, non_null(list_of(non_null(:monitor_period_count))))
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

  input_object :community_finding_filter do
    field(:period, :monitor_period)
    field(:detector, :string)
    field(:status, :finding_status)
    field(:component, :string)
    field(:include_inactive, :boolean)
    field(:sort, :finding_sort)
    field(:periods, :monitor_periods)
    field(:from, :datetime)
    field(:until, :datetime)
  end

  input_object :community_finding_evidence_filter do
    field(:login, :string)
    field(:ticket_id, :id)
  end

  object :community_finding do
    field(:source, non_null(:string))
    field(:category, non_null(:finding_category))
    field(:severity, non_null(:finding_severity))
    field(:impact, non_null(:finding_impact))
    field(:created_at, :datetime)
    field(:computed_at, non_null(:datetime))
    field(:period, :monitor_period)

    field(:status, non_null(:finding_status),
      resolve: &GroupherServerWeb.Resolvers.Monitor.Presentation.finding_status/3
    )

    field(:finding_id, non_null(:id))
    field(:snapshot_token, non_null(:string))
    field(:component, non_null(:string))
    field(:detector, non_null(:string))
    field(:reason, non_null(:string))
    field(:title, non_null(:string))
    field(:active, non_null(:boolean))
    field(:evaluation_status, :finding_evaluation_status)
    field(:sample_count, :integer)
    field(:last_confirmed_at, :datetime)
    field(:occurrences, non_null(:integer))
    field(:ratio_ppm, non_null(:integer))
    field(:metrics, non_null(:json))
    field(:first_seen_at, non_null(:datetime))
    field(:last_seen_at, non_null(:datetime))
    field(:window_from, non_null(:datetime))
    field(:window_until, non_null(:datetime))
    field(:ingested_before, non_null(:datetime))
  end

  object :community_findings do
    field(:total, non_null(:integer))
    field(:groups, non_null(list_of(non_null(:monitor_period_count))))
    field(:entries, non_null(list_of(non_null(:community_finding))))
    field(:has_next_page, non_null(:boolean))
    field(:end_cursor, :string)
  end

  object :community_finding_evidence do
    field(:evidence_complete, non_null(:boolean))
    field(:entries, non_null(list_of(non_null(:community_log))))
    field(:evidence_expired, non_null(:boolean))
    field(:retained_after, non_null(:datetime))
    field(:has_next_page, non_null(:boolean))
    field(:end_cursor, :string)
  end
end
