defmodule GroupherServerWeb.Schema.Monitor.Mcp do
  @moduledoc """
  MCP Insights 的平台调用摘要、筛选和 Traces 查询。

      Dash MCP Insights -> 平台 GraphQL -> Monitor.Resolver
  """
  use Absinthe.Schema.Notation

  alias GroupherServer.Passport
  alias Passport.GateAction, as: Action
  alias GroupherServerWeb.Middleware, as: M
  alias GroupherServerWeb.Resolvers.Monitor.Mcp

  input_object :mcp_call_filter do
    field(:periods, :monitor_periods)
    field(:tool, :string)
    field(:result, :string)
    field(:failure_stage, :string)
    field(:failure_field, :string)
    field(:missing_failure_field, :boolean)
    field(:error_code, :string)
    field(:request_id, :string)
    field(:login, :string)
    field(:community_slug, :string)
    field(:client, :string)
    field(:transport, :string)
    field(:mcp_release, :string)
    field(:api_release, :string)
    field(:intent, :string)
    field(:window_days, :integer)
    field(:window_start, :datetime)
    field(:window_end, :datetime)
    field(:visible_until, :datetime)
  end

  object :mcp_call_summary do
    field(:days, :integer)
    field(:dimension, :string)
    field(:received, :string)
    field(:allowed, list_of(non_null(:string)))
  end

  object :mcp_call do
    field(:call_id, non_null(:id))
    field(:request_id, :string)
    field(:tool, non_null(:string))
    field(:occurred_at, non_null(:datetime))
    field(:inserted_at, non_null(:datetime))
    field(:duration_ms, non_null(:integer))
    field(:result, non_null(:string))
    field(:failure_stage, :string)
    field(:failure_field, :string)
    field(:error_code, :string)
    field(:upstream_result, :string)
    field(:login, :string)
    field(:community_slug, :string)
    field(:client, :string)
    field(:client_version, :string)
    field(:transport, non_null(:string))
    field(:summary, :mcp_call_summary, resolve: &Mcp.summary/3)
    field(:mcp_release, :string)
    field(:api_release, :string)
    field(:intent, :string)
  end

  object :mcp_calls do
    field(:groups, non_null(list_of(non_null(:monitor_period_count))))
    field(:entries, non_null(list_of(non_null(:mcp_call))))
    field(:has_next_page, non_null(:boolean))
    field(:end_cursor, :string)
    field(:retained_after, non_null(:datetime))
    field(:window_start, non_null(:datetime))
    field(:window_end, non_null(:datetime))
    field(:visible_until, non_null(:datetime))
    field(:latest_received_at, :datetime)
  end

  input_object :mcp_finding_evidence_filter do
    field(:login, :string)
    field(:community_slug, :string)
    field(:request_id, :string)
  end

  object :mcp_finding do
    field(:category, non_null(:finding_category))
    field(:severity, non_null(:finding_severity))
    field(:impact, non_null(:finding_impact))
    field(:created_at, :datetime)
    field(:period, :monitor_period)
    field(:snapshot_token, non_null(:string))
    field(:finding_id, non_null(:id))
    field(:source, non_null(:string))
    field(:component, non_null(:string))
    field(:detector, non_null(:string))
    field(:detector_version, non_null(:integer))
    field(:reason, non_null(:string))
    field(:title, non_null(:string))
    field(:active, non_null(:boolean))
    field(:evaluation_status, :finding_evaluation_status)
    field(:sample_count, :integer)
    field(:last_confirmed_at, :datetime)

    field(:status, non_null(:finding_status),
      resolve: &GroupherServerWeb.Resolvers.Monitor.Presentation.finding_status/3
    )

    field(:status_version, non_null(:integer))
    field(:disposition_at, :datetime)
    field(:disposition_release, :string)
    field(:recurrence_at, :datetime)
    field(:recurrence_release, :string)
    field(:recurrence_from, :datetime)
    field(:recurrence_until, :datetime)
    field(:recurrence_ingested_before, :datetime)

    field(:product_links, non_null(list_of(non_null(:mcp_finding_product_link))),
      resolve: &Mcp.product_links/3
    )

    field(:occurrences, non_null(:integer))
    field(:ratio_ppm, non_null(:integer))
    field(:metrics, non_null(:json))
    field(:first_seen_at, non_null(:datetime))
    field(:last_seen_at, non_null(:datetime))
    field(:computed_at, non_null(:datetime))
    field(:window_from, non_null(:datetime))
    field(:window_until, non_null(:datetime))
    field(:ingested_before, non_null(:datetime))
  end

  object :mcp_findings do
    field(:total, non_null(:integer))
    field(:groups, non_null(list_of(non_null(:monitor_period_count))))
    field(:entries, non_null(list_of(non_null(:mcp_finding))))
    field(:has_next_page, non_null(:boolean))
    field(:end_cursor, :string)
    field(:latest_analyzed_at, :datetime, resolve: &Mcp.latest_analysis/3)
  end

  object :mcp_finding_evidence do
    field(:window_start, non_null(:datetime))
    field(:window_end, non_null(:datetime))
    field(:visible_until, non_null(:datetime))
    field(:mcp_release, :string)
    field(:entries, non_null(list_of(non_null(:mcp_call))))
    field(:has_next_page, non_null(:boolean))
    field(:end_cursor, :string)
    field(:evidence_complete, non_null(:boolean))
    field(:evidence_expired, non_null(:boolean))
    field(:retained_after, non_null(:datetime))
  end

  object :mcp_feedback_entry do
    field(:call_id, non_null(:id))
    field(:category, non_null(:string))
    field(:tool, non_null(:string))
    field(:occurred_at, non_null(:datetime))
  end

  object :mcp_feedback_page do
    field(:eligible_calls, non_null(:integer))
    field(:feedback_calls, non_null(:integer))
    field(:entries, non_null(list_of(non_null(:mcp_feedback_entry))))
    field(:has_next_page, non_null(:boolean))
    field(:end_cursor, :string)
    field(:window_start, non_null(:datetime))
    field(:window_end, non_null(:datetime))
    field(:visible_until, non_null(:datetime))
  end

  object :mcp_insights_tool_metrics do
    field(:tool, non_null(:string))
    field(:total, non_null(:integer))
    field(:succeeded, non_null(:integer))
    field(:rejected, non_null(:integer))
    field(:failed, non_null(:integer))
    field(:unavailable, non_null(:integer))
    field(:unknown, non_null(:integer))
    field(:p95_duration_ms, :float)
  end

  object :mcp_insights_overview do
    field(:total, non_null(:integer))
    field(:succeeded, non_null(:integer))
    field(:rejected, non_null(:integer))
    field(:failed, non_null(:integer))
    field(:unavailable, non_null(:integer))
    field(:unknown, non_null(:integer))
    field(:p95_duration_ms, :float)
    field(:distinct_users, non_null(:integer))
    field(:distinct_communities, non_null(:integer))
    field(:tools, non_null(list_of(non_null(:mcp_insights_tool_metrics))))
    field(:window_start, non_null(:datetime))
    field(:window_end, non_null(:datetime))
    field(:visible_until, non_null(:datetime))
    field(:latest_received_at, :datetime)
    field(:latest_analyzed_at, :datetime, resolve: &Mcp.latest_analysis/3)
  end

  object :mcp_finding_release_sample do
    field(:release, non_null(:string))
    field(:samples, non_null(:integer), resolve: fn sample, _, _ -> {:ok, sample.sample_size} end)
    field(:occurrences, non_null(:integer))
    field(:ratio_ppm, :integer)
    field(:threshold_met, :boolean)
    field(:evidence_status, non_null(:string))
  end

  object :mcp_finding_version_comparison do
    field(:window_start, non_null(:datetime))
    field(:window_end, non_null(:datetime))
    field(:visible_until, non_null(:datetime))
    field(:baseline, non_null(:mcp_finding_release_sample))
    field(:current, non_null(:mcp_finding_release_sample))
  end

  enum :mcp_finding_product_type do
    value(:feedback_post)
    value(:roadmap)
    value(:changelog)
  end

  object :mcp_finding_product_preview do
    field(:title, non_null(:string))
    field(:body, non_null(:string))
    field(:preview_token, non_null(:string))
  end

  object :mcp_finding_product_link do
    field(:product_type, non_null(:mcp_finding_product_type), resolve: &Mcp.product_type/3)
    field(:community_slug, non_null(:string))
    field(:target_ref, non_null(:string))
    field(:href, non_null(:string))
    field(:inserted_at, non_null(:datetime))
  end

  object :monitor_mcp_queries do
    @desc "读取固定窗口内的 MCP 工具调用统计。"
    field :mcp_insights_overview, non_null(:mcp_insights_overview) do
      arg(:filter, :mcp_call_filter)
      middleware(M.Passport, action: Action.mcp_insights_read())
      resolve(&Mcp.overview/3)
    end

    @desc "按平台权限读取可追到原调用的 Agent 反馈。"
    field :paged_mcp_feedback, non_null(:mcp_feedback_page) do
      arg(:filter, :mcp_call_filter)
      arg(:category, :string)
      arg(:first, :integer)
      arg(:after, :string)
      middleware(M.Passport, action: Action.mcp_insights_read())
      resolve(&Mcp.feedback/3)
    end

    @desc "列出持有平台 MCP Insights 读取权限的管理员可见的调用摘要。"
    field :paged_mcp_calls, non_null(:mcp_calls) do
      arg(:filter, :mcp_call_filter)
      arg(:first, :integer)
      arg(:after, :string)
      middleware(M.Passport, action: Action.mcp_insights_read())
      resolve(&Mcp.page/3)
    end

    @desc "在相同筛选和平台权限下读取指定调用。"
    field :mcp_call, :mcp_call do
      arg(:call_id, non_null(:id))
      arg(:filter, :mcp_call_filter)
      middleware(M.Passport, action: Action.mcp_insights_read())
      resolve(&Mcp.read/3)
    end

    @desc "分页列出合法平台读取者可查看的 MCP 发现。"
    field :paged_mcp_findings, non_null(:mcp_findings) do
      arg(:component, :string)
      arg(:detector, :string)
      arg(:include_inactive, :boolean)
      arg(:status, :finding_status)
      arg(:sort, :finding_sort)
      arg(:periods, :monitor_periods)
      arg(:period, :monitor_period)
      arg(:from, :datetime)
      arg(:until, :datetime)
      arg(:first, :integer)
      arg(:after, :string)
      middleware(M.Passport, action: Action.mcp_insights_read())
      resolve(&Mcp.findings/3)
    end

    @desc "获取平台 MCP 发现及其用于下钻的固定窗口。"
    field :mcp_finding, :mcp_finding do
      arg(:finding_id, non_null(:id))
      middleware(M.Passport, action: Action.mcp_insights_read())
      resolve(&Mcp.finding/3)
    end

    @desc "沿用发现窗口分页读取脱敏 MCP 调用证据。"
    field :mcp_finding_evidence, non_null(:mcp_finding_evidence) do
      arg(:finding_id, non_null(:id))
      arg(:filter, :mcp_finding_evidence_filter)
      arg(:snapshot_token, non_null(:string))
      arg(:review, :boolean)
      arg(:history, :boolean)
      arg(:first, :integer)
      arg(:after, :string)
      middleware(M.Passport, action: Action.mcp_insights_read())
      resolve(&Mcp.evidence/3)
    end

    field :community_mcp_overview, non_null(:mcp_insights_overview) do
      arg(:community, non_null(:string))
      arg(:filter, :mcp_call_filter)
      middleware(M.Passport, action: Action.mcp_community_read())
      middleware(M.FrontDesk, :community)
      resolve(&Mcp.overview/3)
    end

    field :paged_community_mcp_feedback, non_null(:mcp_feedback_page) do
      arg(:community, non_null(:string))
      arg(:filter, :mcp_call_filter)
      arg(:category, :string)
      arg(:first, :integer)
      arg(:after, :string)
      middleware(M.Passport, action: Action.mcp_community_read())
      middleware(M.FrontDesk, :community)
      resolve(&Mcp.feedback/3)
    end

    field :paged_community_mcp_calls, non_null(:mcp_calls) do
      arg(:community, non_null(:string))
      arg(:filter, :mcp_call_filter)
      arg(:first, :integer)
      arg(:after, :string)
      middleware(M.Passport, action: Action.mcp_community_read())
      middleware(M.FrontDesk, :community)
      resolve(&Mcp.page/3)
    end

    field :community_mcp_call, :mcp_call do
      arg(:community, non_null(:string))
      arg(:call_id, non_null(:id))
      arg(:filter, :mcp_call_filter)
      middleware(M.Passport, action: Action.mcp_community_read())
      middleware(M.FrontDesk, :community)
      resolve(&Mcp.read/3)
    end

    field :paged_community_mcp_findings, non_null(:mcp_findings) do
      arg(:community, non_null(:string))
      arg(:component, :string)
      arg(:detector, :string)
      arg(:include_inactive, :boolean)
      arg(:status, :finding_status)
      arg(:sort, :finding_sort)
      arg(:periods, :monitor_periods)
      arg(:period, :monitor_period)
      arg(:from, :datetime)
      arg(:until, :datetime)
      arg(:first, :integer)
      arg(:after, :string)
      middleware(M.Passport, action: Action.mcp_community_read())
      middleware(M.FrontDesk, :community)
      resolve(&Mcp.findings/3)
    end

    field :community_mcp_finding, :mcp_finding do
      arg(:community, non_null(:string))
      arg(:finding_id, non_null(:id))
      middleware(M.Passport, action: Action.mcp_community_read())
      middleware(M.FrontDesk, :community)
      resolve(&Mcp.finding/3)
    end

    field :community_mcp_finding_evidence, non_null(:mcp_finding_evidence) do
      arg(:community, non_null(:string))
      arg(:finding_id, non_null(:id))
      arg(:filter, :mcp_finding_evidence_filter)
      arg(:snapshot_token, non_null(:string))
      arg(:first, :integer)
      arg(:after, :string)
      middleware(M.Passport, action: Action.mcp_community_read())
      middleware(M.FrontDesk, :community)
      resolve(&Mcp.evidence/3)
    end

    @desc "用相同的窗口和规则对照两个 Worker 发版样本。"
    field :mcp_finding_version_comparison, :mcp_finding_version_comparison do
      arg(:finding_id, non_null(:id))
      arg(:baseline_release, non_null(:string))
      arg(:current_release, non_null(:string))
      arg(:window_start, :datetime)
      arg(:window_end, :datetime)
      resolve(&Mcp.version_comparison/3)
    end

    @desc "预览 MCP 发现的脱敏反馈稿或已有产品项关联。"
    field :preview_mcp_finding_product_link, :mcp_finding_product_preview do
      arg(:finding_id, non_null(:id))
      arg(:community, non_null(:string))
      arg(:product_type, non_null(:mcp_finding_product_type))
      arg(:target_ref, :string)
      resolve(&Mcp.product_preview/3)
    end
  end

  object :monitor_mcp_mutations do
    @desc "使用当前管理权限和处置版本更新 MCP Finding。"
    field :update_mcp_finding_status, :mcp_finding do
      arg(:finding_id, non_null(:id))
      arg(:status, non_null(:finding_status))
      arg(:expected_version, non_null(:integer))
      arg(:release, :string)
      resolve(&Mcp.update_status/3)
    end

    @desc "经目标社区写权限复核后提交有签名的产品预览。"
    field :commit_mcp_finding_product_link, :mcp_finding_product_link do
      arg(:finding_id, non_null(:id))
      arg(:community, non_null(:string))
      arg(:product_type, non_null(:mcp_finding_product_type))
      arg(:target_ref, :string)
      arg(:preview_token, non_null(:string))
      arg(:command_id, non_null(:id))
      resolve(&Mcp.product_commit/3)
    end
  end
end
