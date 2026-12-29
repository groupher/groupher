defmodule GroupherServerWeb.Schema.Monitor.Sources do
  @moduledoc """
  三来源各自授权、加载与失败的摘要和独立问题分组。

      Dash 来源区域 -> 独立 Passport 字段 -> Sources Resolver -> Monitor
  """
  use Absinthe.Schema.Notation
  alias GroupherServer.Passport
  alias Passport.GateAction, as: Action
  alias GroupherServerWeb.Middleware, as: M
  alias GroupherServerWeb.Resolvers.Monitor.Sources

  object :monitor_detector_run do
    field(:detector, non_null(:string))
    field(:attempt_status, :string)
    field(:attempt_id, :id)
    field(:attempt_sequence, non_null(:integer))
    field(:rule_version, :integer)
    field(:attempt_version, :integer)
    field(:attempt_reason, :string)
    field(:evaluation_status, :string)
    field(:sample_count, :integer)
    field(:attempt_started_at, :datetime)
    field(:attempt_deadline, :datetime)
    field(:attempt_finished_at, :datetime)
    field(:attempt_from, :datetime)
    field(:attempt_until, :datetime)
    field(:attempt_ingested_before, :datetime)
    field(:completed_from, :datetime)
    field(:completed_until, :datetime)
    field(:completed_ingested_before, :datetime)
    field(:succeeded_at, :datetime)
  end

  enum :monitor_source_health_state do
    value(:observed)
    value(:not_observed)
    value(:unavailable)
  end

  object :monitor_source_health do
    meta(:restricted, true)
    field(:state, non_null(:monitor_source_health_state), meta: [visibility: :public])
    field(:verified, non_null(:boolean), meta: [visibility: :public])
    field(:report_scope, non_null(:monitor_coverage_scope), meta: [visibility: :public])
    field(:observed_since, :datetime)
    field(:last_failure_at, :datetime)

    field(:reason, :string,
      resolve: &GroupherServerWeb.Resolvers.Monitor.Presentation.health_reason/3
    )
  end

  object :monitor_runtime do
    field(:total, non_null(:integer))
    field(:window_start, non_null(:datetime))
    field(:window_end, non_null(:datetime))
    field(:visible_until, non_null(:datetime))
    field(:info, :integer)
    field(:warning, :integer)
    field(:error, :integer)
    field(:succeeded, :integer)
    field(:rejected, :integer)
    field(:failed, :integer)
    field(:unavailable, :integer)
    field(:unknown, :integer)
    field(:success_samples, :integer)
    field(:success_ratio_ppm, :integer)
    field(:p95_duration_ms, :float)
    field(:coverage, :api_metric_coverage)
    field(:server_error_rate, :api_rate_metric)
    field(:execution_failure_rate, :api_rate_metric)
    field(:authorization_rate, :api_rate_metric)
    field(:slow_request_rate, :api_rate_metric)
  end

  object :monitor_source_summary do
    meta(:restricted, true)
    field(:source, non_null(:string), meta: [visibility: :public])
    field(:source_health, non_null(:monitor_source_health), meta: [visibility: :public])
    field(:active_total, non_null(:integer), meta: [visibility: :public])
    field(:recent_findings, non_null(list_of(non_null(:community_finding))))
    field(:detector_runs, non_null(list_of(non_null(:monitor_detector_run))))
    field(:runtime, non_null(:monitor_runtime))
  end

  object :monitor_source_queries do
    field :community_logs_summary, :monitor_source_summary do
      meta(:public_contract, true)
      meta(:public_limits, window: [start: :from, stop: :until, days: 30])
      arg(:community, non_null(:string))
      arg(:from, non_null(:datetime))
      arg(:until, non_null(:datetime))
      middleware(M.Passport, action: Action.logger_read())
      middleware(M.FrontDesk, :community)
      resolve(&Sources.summary_logs/3)
    end

    field :community_logs_finding_groups, :monitor_finding_groups do
      arg(:community, non_null(:string))
      arg(:filter, :community_finding_filter)
      middleware(M.Passport, action: Action.logger_read())
      middleware(M.FrontDesk, :community)
      resolve(&Sources.groups_logs/3)
    end

    field :community_mcp_summary, :monitor_source_summary do
      meta(:public_contract, true)
      meta(:public_limits, window: [start: :from, stop: :until, days: 30])
      arg(:community, non_null(:string))
      arg(:from, non_null(:datetime))
      arg(:until, non_null(:datetime))
      middleware(M.Passport, action: Action.mcp_community_read())
      middleware(M.FrontDesk, :community)
      resolve(&Sources.summary_mcp/3)
    end

    field :community_mcp_finding_groups, :monitor_finding_groups do
      arg(:community, non_null(:string))
      arg(:filter, :community_finding_filter)
      middleware(M.Passport, action: Action.mcp_community_read())
      middleware(M.FrontDesk, :community)
      resolve(&Sources.groups_mcp/3)
    end

    field :community_api_summary, :monitor_source_summary do
      meta(:public_contract, true)
      meta(:public_limits, window: [start: :from, stop: :until, days: 30])
      arg(:community, non_null(:string))
      arg(:from, non_null(:datetime))
      arg(:until, non_null(:datetime))
      middleware(M.Passport, action: Action.api_monitor_read())
      middleware(M.FrontDesk, :community)
      resolve(&Sources.summary_api/3)
    end

    field :platform_logs_summary, :monitor_source_summary do
      arg(:from, non_null(:datetime))
      arg(:until, non_null(:datetime))
      middleware(M.Passport, action: Action.logger_platform_read())
      resolve(&Sources.summary_logs/3)
    end

    field :platform_logs_finding_groups, :monitor_finding_groups do
      arg(:filter, :community_finding_filter)
      middleware(M.Passport, action: Action.logger_platform_read())
      resolve(&Sources.groups_logs/3)
    end

    field :platform_mcp_summary, :monitor_source_summary do
      arg(:from, non_null(:datetime))
      arg(:until, non_null(:datetime))
      middleware(M.Passport, action: Action.mcp_insights_read())
      resolve(&Sources.summary_mcp/3)
    end

    field :platform_mcp_finding_groups, :monitor_finding_groups do
      arg(:filter, :community_finding_filter)
      middleware(M.Passport, action: Action.mcp_insights_read())
      resolve(&Sources.groups_mcp/3)
    end

    field :platform_api_summary, :monitor_source_summary do
      arg(:from, non_null(:datetime))
      arg(:until, non_null(:datetime))
      middleware(M.Passport, action: Action.api_monitor_platform_read())
      resolve(&Sources.summary_api/3)
    end
  end
end
