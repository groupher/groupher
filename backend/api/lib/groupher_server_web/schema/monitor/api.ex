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
  end
end
