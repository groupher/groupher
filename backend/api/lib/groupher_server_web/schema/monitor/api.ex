defmodule GroupherServerWeb.Schema.Monitor.Api do
  @moduledoc """
  API transport 与准入决定的独立只读视图。

      平台或社区字段 -> Passport -> API 查询 Resolver
  """
  use Absinthe.Schema.Notation

  alias GroupherServer.Passport
  alias Passport.GateAction, as: Action
  alias GroupherServerWeb.Middleware, as: M
  alias GroupherServerWeb.Resolvers.Monitor.Api

  enum :api_observation_type do
    value(:requests)
    value(:decisions)
  end

  enum :api_execution_status do
    value(:succeeded, as: "succeeded")
    value(:partial_failed, as: "partial_failed")
    value(:failed, as: "failed")
    value(:not_executed, as: "not_executed")
    value(:unknown, as: "unknown")
  end

  enum :api_access_stage do
    value(:origin_validation, as: "origin_validation")
    value(:credential_authentication, as: "credential_authentication")
    value(:operation_admission, as: "operation_admission")
    value(:field_authorization, as: "field_authorization")
  end

  enum :monitor_record_order do
    value(:recent)
    value(:oldest)
    value(:slowest)
    value(:fastest)
  end

  input_object :api_observation_filter do
    field(:record_type, non_null(:api_observation_type))
    field(:after, non_null(:datetime))
    field(:before, non_null(:datetime))
    field(:request_id, :string)
    field(:credential_id, :id)
    field(:login, :string)
    field(:sort, :monitor_record_order)
    field(:status, :integer)
    field(:execution_status, :api_execution_status)
    field(:min_duration_ms, :integer)
    field(:max_duration_ms, :integer)
    field(:operation_type, :string)
    field(:stage, :api_access_stage)
    field(:action, :string)
    field(:result, :string)
    field(:reason, :string)
  end

  object :api_observation do
    field(:detected_record, :api_observation)
    field(:detected_at, :datetime)
    field(:rechecked_at, :datetime)
    field(:record_id, non_null(:id))
    field(:record_type, non_null(:api_observation_type))
    field(:completed_at, :datetime)
    field(:execution_status, :api_execution_status)
    field(:execution_error_count, :integer)
    field(:execution_error_classes, list_of(non_null(:string)))
    field(:operation_type, :string)
    field(:root_field_count, :integer)
    field(:access_complete, :boolean)
    field(:stage, :api_access_stage)
    field(:request_id, :string)
    field(:occurred_at, non_null(:datetime))
    field(:duration_ms, :integer)
    field(:status, :integer)
    field(:action, :string)
    field(:result, :string)
    field(:reason, :string)
  end

  object :api_observations do
    field(:entries, non_null(list_of(non_null(:api_observation))))
    field(:total, non_null(:integer))
    field(:end_cursor, :string)
    field(:has_next_page, non_null(:boolean))
    field(:snapshot_token, non_null(:string))
    field(:visible_until, non_null(:datetime))
    field(:retained_after, non_null(:datetime))
    field(:window_start, non_null(:datetime))
    field(:window_end, non_null(:datetime))
  end

  object :api_observation_detail do
    field(:record, non_null(:api_observation))
    field(:related_request, :api_observation)
    field(:related_decisions, :api_observations)
  end

  enum :api_metric_state do
    value(:available)
    value(:unavailable)
    value(:no_samples)
  end

  enum :monitor_metric_coverage_state do
    value(:complete)
    value(:partial)
    value(:unavailable)
  end

  enum :monitor_coverage_scope do
    value(:node)
    value(:cluster)
  end

  enum :api_metric_reason do
    value(:producer_topology_unverified)
    value(:producer_unreachable)
    value(:producer_protocol_invalid)
    value(:producer_coverage_started_late)
    value(:producer_delivery_pending)
    value(:producer_delivery_failed)
    value(:not_observed)
    value(:window_not_observed)
    value(:retention_truncated)
    value(:coverage_started_late)
    value(:health_history_truncated)
    value(:collection_failed)
    value(:attribution_unavailable)
    value(:invalid_collector_topology)
    value(:collector_nodes_missing)
    value(:collector_topology_unverified)
    value(:collector_unreachable)
    value(:collector_environment_mismatch)
    value(:collector_protocol_invalid)
    value(:incomplete_requests)
    value(:unknown_http_status)
    value(:unknown_execution_result)
    value(:missing_duration)
    value(:incomplete_field_decisions)
    value(:unknown_stage)
    value(:denied_only_stage)
  end

  input_object :api_time_bucket_input do
    field(:window_start, non_null(:datetime))
    field(:window_end, non_null(:datetime))
  end

  object :api_rate_metric do
    field(:numerator, non_null(:integer))
    field(:denominator, non_null(:integer))
    field(:ratio_ppm, :integer)
    field(:state, non_null(:api_metric_state))
    field(:reasons, non_null(list_of(non_null(:api_metric_reason))))
  end

  object :api_metric_coverage do
    field(:supported, non_null(:boolean))
    field(:state, non_null(:monitor_metric_coverage_state))
    field(:report_scope, non_null(:monitor_coverage_scope))
    field(:coverage_from, :datetime)
    field(:covered_from, :datetime)
    field(:covered_until, :datetime)
    field(:reasons, non_null(list_of(non_null(:api_metric_reason))))
  end

  object :api_access_stage_stats do
    field(:stage, :api_access_stage)
    field(:total, non_null(:integer))
    field(:allowed, non_null(:integer))
    field(:denied, non_null(:integer))
    field(:rejection_rate, non_null(:api_rate_metric))
  end

  object :api_metrics do
    field(:total, non_null(:integer))
    field(:p95_duration_ms, :float)
    field(:http_samples, :integer)
    field(:server_errors, :integer)
    field(:execution_samples, :integer)
    field(:execution_failures, :integer)
    field(:succeeded, :integer)
    field(:partial_failed, :integer)
    field(:failed, :integer)
    field(:not_executed, :integer)
    field(:unknown, :integer)
    field(:duration_samples, :integer)
    field(:slow_requests, :integer)
    field(:server_error_rate, :api_rate_metric)
    field(:execution_failure_rate, :api_rate_metric)
    field(:slow_request_rate, :api_rate_metric)
    field(:authorization_rate, :api_rate_metric)
    field(:coverage, non_null(:api_metric_coverage))
    field(:stages, non_null(list_of(non_null(:api_access_stage_stats))))
  end

  object :api_stats_bucket do
    field(:window_start, non_null(:datetime))
    field(:window_end, non_null(:datetime))
    field(:total, :integer)
    field(:observed_total, non_null(:integer))
    field(:metrics, non_null(:api_metrics))
  end

  object :api_stats do
    import_fields(:api_metrics)
    field(:record_type, non_null(:api_observation_type))
    field(:buckets, non_null(list_of(non_null(:api_stats_bucket))))
    field(:slow_threshold_ms, non_null(:integer))
    field(:snapshot_token, non_null(:string))
    field(:window_start, non_null(:datetime))
    field(:window_end, non_null(:datetime))
    field(:visible_until, non_null(:datetime))
    field(:retained_after, non_null(:datetime))
  end

  object :api_finding_evidence do
    field(:entries, non_null(list_of(non_null(:api_observation))))
    field(:evidence_expired, non_null(:boolean))
    field(:retained_after, non_null(:datetime))
    field(:has_next_page, non_null(:boolean))
    field(:end_cursor, :string)
  end

  object :monitor_api_queries do
    field :paged_platform_api_events, :api_observations do
      arg(:filter, non_null(:api_observation_filter))
      arg(:cursor, :string)
      arg(:snapshot_token, :string)
      arg(:first, :integer)
      middleware(M.Passport, action: Action.api_monitor_platform_read())
      resolve(&Api.page/3)
    end

    field :paged_community_api_events, :api_observations do
      arg(:community, non_null(:string))
      arg(:filter, non_null(:api_observation_filter))
      arg(:cursor, :string)
      arg(:snapshot_token, :string)
      arg(:first, :integer)
      middleware(M.Passport, action: Action.api_monitor_read())
      middleware(M.FrontDesk, :community)
      resolve(&Api.page/3)
    end

    field :platform_api_observation, :api_observation_detail do
      arg(:record_type, non_null(:api_observation_type))
      arg(:record_id, non_null(:id))
      middleware(M.Passport, action: Action.api_monitor_platform_read())
      resolve(&Api.detail/3)
    end

    field :community_api_observation, :api_observation_detail do
      arg(:community, non_null(:string))
      arg(:record_type, non_null(:api_observation_type))
      arg(:record_id, non_null(:id))
      middleware(M.Passport, action: Action.api_monitor_read())
      middleware(M.FrontDesk, :community)
      resolve(&Api.detail/3)
    end

    field :platform_api_stats, :api_stats do
      arg(:filter, non_null(:api_observation_filter))
      arg(:buckets, list_of(non_null(:api_time_bucket_input)))
      arg(:slow_threshold_ms, :integer)
      middleware(M.Passport, action: Action.api_monitor_platform_read())
      resolve(&Api.stats/3)
    end

    field :community_api_stats, :api_stats do
      arg(:community, non_null(:string))
      arg(:filter, non_null(:api_observation_filter))
      arg(:buckets, list_of(non_null(:api_time_bucket_input)))
      arg(:slow_threshold_ms, :integer)
      middleware(M.Passport, action: Action.api_monitor_read())
      middleware(M.FrontDesk, :community)
      resolve(&Api.stats/3)
    end

    field :paged_community_api_findings, :community_findings do
      arg(:community, non_null(:string))
      arg(:filter, :community_finding_filter)
      arg(:first, :integer)
      arg(:cursor, :string)
      middleware(M.Passport, action: Action.api_monitor_read())
      middleware(M.FrontDesk, :community)
      resolve(&Api.findings/3)
    end

    field :community_api_finding, :community_finding do
      arg(:community, non_null(:string))
      arg(:finding_id, non_null(:id))
      middleware(M.Passport, action: Action.api_monitor_read())
      middleware(M.FrontDesk, :community)
      resolve(&Api.finding/3)
    end

    field :community_api_finding_evidence, :api_finding_evidence do
      arg(:community, non_null(:string))
      arg(:finding_id, non_null(:id))
      arg(:snapshot_token, non_null(:string))
      arg(:first, :integer)
      arg(:cursor, :string)
      middleware(M.Passport, action: Action.api_monitor_read())
      middleware(M.FrontDesk, :community)
      resolve(&Api.evidence/3)
    end

    field :community_api_finding_groups, :monitor_finding_groups do
      arg(:community, non_null(:string))
      arg(:filter, :community_finding_filter)
      middleware(M.Passport, action: Action.api_monitor_read())
      middleware(M.FrontDesk, :community)
      resolve(&Api.groups/3)
    end

    field :paged_platform_api_findings, :community_findings do
      arg(:filter, :community_finding_filter)
      arg(:first, :integer)
      arg(:cursor, :string)
      middleware(M.Passport, action: Action.api_monitor_platform_read())
      resolve(&Api.findings/3)
    end

    field :platform_api_finding, :community_finding do
      arg(:finding_id, non_null(:id))
      middleware(M.Passport, action: Action.api_monitor_platform_read())
      resolve(&Api.finding/3)
    end

    field :platform_api_finding_evidence, :api_finding_evidence do
      arg(:finding_id, non_null(:id))
      arg(:snapshot_token, non_null(:string))
      arg(:first, :integer)
      arg(:cursor, :string)
      middleware(M.Passport, action: Action.api_monitor_platform_read())
      resolve(&Api.evidence/3)
    end

    field :platform_api_finding_groups, :monitor_finding_groups do
      arg(:filter, :community_finding_filter)
      middleware(M.Passport, action: Action.api_monitor_platform_read())
      resolve(&Api.groups/3)
    end
  end
end
