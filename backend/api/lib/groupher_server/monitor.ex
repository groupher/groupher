defmodule GroupherServer.Monitor do
  @moduledoc """
  持久化日志事件、逐条检查输入与读取审计。

  调用方验证资源和操作者权限，并提供可信类型和身份完成读写。

      Authorized caller -> Monitor -> Logs or Findings
  """

  alias __MODULE__.Logs

  @doc "声明只在 Monitor 入口可用的日志检索。"
  defdelegate search_resources(), to: Logs.Search

  @doc "按当前 Passport 事实发现日志字段。"
  defdelegate search_capabilities(ctx), to: Logs.Search

  @doc "执行日志游标查询并记录读取审计。"
  defdelegate search(query, ctx, pagi), to: Logs.Search

  @doc "记录检索计划拒绝。"
  defdelegate audit_denied(ctx, reason), to: Logs.Search

  @doc "保存一条日志事件。相同事件标识重投时返回原记录。"
  defdelegate record_log(attrs), to: Logs, as: :record

  @doc "在 Ticket 确认事务内原子保存事件与逐条关联。"
  defdelegate ticket_projection_record(attrs, inputs),
    to: Logs,
    as: :record_ticket_projection

  @doc "使用调用方已验证的社区权限读取日志列表、统计或详情。"
  defdelegate read_logs(community_id, actor_id, action, filter), to: Logs, as: :read

  @doc "检查同一社区的 Logs 授权及可选用户检索权限。"
  def community_logs_access(actor, community_id, scope, login) do
    range = {:community, community_id}

    with {:ok, :pass} <- __MODULE__.Gate.read_access(actor, range, "logs", scope) do
      __MODULE__.Gate.logs_user_access(actor, range, scope, login)
    end
  end

  @doc "使用字段内权限读取平台日志。"
  defdelegate platform_logs(actor, facts, action, filter), to: Logs, as: :platform_read

  @doc "使用字段内权限读取来源对应的发现或证据。"
  defdelegate visible_findings(action, scope, source, actor, facts, options),
    to: __MODULE__.Findings,
    as: :visible

  @doc "独立读取授权来源的完整问题分组。"
  defdelegate finding_groups(scope, source, actor, facts, options),
    to: __MODULE__.Findings.Query,
    as: :visible_groups

  @doc "独立读取来源运行指标与当前活跃问题。"
  defdelegate source_summary(scope, source, actor, facts, options),
    to: __MODULE__.Summary,
    as: :read

  @doc "记录已执行的社区日志读取及筛选。"
  defdelegate record_log_read_audit(community_id, actor_id, action, filter, outcome),
    to: Logs,
    as: :audit

  @doc "记录一次领域拒绝的日志读取。"
  defdelegate record_denied_log_read(community_id, actor_id, action, filter),
    to: Logs,
    as: :read_denied

  @doc "分别按事件与读取审计的留存截止点清理一批日志数据。"
  defdelegate prune_logs(event_cutoff, audit_cutoff, limit), to: Logs, as: :prune

  @doc "通过独立出口报告脱敏采集信号，不依赖监控数据库。"
  defdelegate report_collection(source, result, attrs), to: __MODULE__.Collection, as: :event

  @doc "保存可信入口的单次凭据访问决策。"
  defdelegate record_credential_access(attrs), to: __MODULE__.Access, as: :record

  @doc "在准入前保存已认证的 API 请求。"
  defdelegate reserve_api_request(attrs), to: __MODULE__.API, as: :reserve

  @doc "在执行前绑定真实目标事实，采集失败保留业务路径。"
  defdelegate api_request_target(attrs), to: __MODULE__.API, as: :target

  @doc "补齐已保存的 API 请求结果与确认的社区归属。"
  defdelegate complete_api_request(attrs), to: __MODULE__.API, as: :complete

  @doc "记录 API transport 的最终 HTTP 结果。"
  defdelegate record_api_request(attrs), to: __MODULE__.API, as: :record

  @doc "分别查询请求与准入决定。"
  defdelegate page_api_observations(range, actor, scope, options), to: __MODULE__.API, as: :page

  @doc "直接读取已授权的 API 记录及关联。"
  defdelegate api_observation(range, actor, scope, options), to: __MODULE__.API, as: :detail

  @doc "读取与记录列表同范围的 API 指标和趋势。"
  defdelegate api_stats(range, actor, scope, options), to: __MODULE__.API, as: :stats

  @doc "清理已超过留存期的 API 请求与准入记录。"
  defdelegate prune_api_events(cutoff, limit), to: __MODULE__.API, as: :prune

  @doc "返回 API 检测调度与领域规则共用的窗口配置。"
  defdelegate api_finding_schedule(), to: __MODULE__.Findings.ApiRules, as: :schedule

  @doc "列出 API 观测记录及未恢复问题涉及的社区，用于有界调度。"
  defdelegate api_finding_communities(after_id, limit, now),
    to: __MODULE__.Findings.ApiQuery,
    as: :community_page

  @doc "写入托管 MCP 工具调用的白名单摘要。"
  defdelegate mcp_call_record(attrs), to: __MODULE__.Mcp, as: :record

  @doc "按全局权限查询托管 MCP 调用。"
  defdelegate mcp_calls_page(actor, filters, opts), to: __MODULE__.Mcp, as: :page

  @doc "读取匹配当前视图的托管 MCP 调用。"
  defdelegate mcp_call(actor, call_id, filters), to: __MODULE__.Mcp, as: :read

  @doc "读取由托管入口确认社区归属的 MCP 视图。"
  defdelegate mcp_view(action, actor, range, facts, filters, opts),
    to: __MODULE__.Mcp.Workflow,
    as: :view

  @doc "分页取得窗口内有可信归属的 MCP 社区或仍需复核的发现。"
  defdelegate mcp_finding_communities(after_id, limit, now),
    to: __MODULE__.Findings.McpQuery,
    as: :community_page

  @doc """
  按可信生产者水位补算 MCP 最近窗口，并有界推进至已闭合窗口。

  ## Examples

      Monitor.mcp_finding_scan(:global, :mcp_parameter_error, ~U[2026-12-19 10:00:00Z], ~U[2026-12-19 10:00:01Z])
  """
  defdelegate mcp_finding_scan(scope, detector, latest, now),
    to: __MODULE__.Findings.McpScheduler,
    as: :scan

  @doc "分批清理过期 MCP 调用。"
  defdelegate mcp_calls_prune(cutoff, limit), to: __MODULE__.Mcp, as: :prune

  @doc "校验平台 MCP Insights 的全局读取权限。"
  defdelegate mcp_insights_access(actor), to: __MODULE__.Mcp, as: :authorize

  @doc "保存托管 Worker 提交的可信反馈。"
  defdelegate mcp_feedback_record(attrs), to: __MODULE__.Mcp, as: :feedback_record

  @doc "分页读取按固定窗口筛选的平台反馈。"
  defdelegate mcp_feedback_page(actor, filters, opts), to: __MODULE__.Mcp, as: :feedback_page

  @doc "读取平台调用和工具的同窗口汇总。"
  defdelegate mcp_insights_overview(actor, filters), to: __MODULE__.Mcp, as: :overview

  @doc "提交平台 MCP 发现处置并核对预期版本。"
  def mcp_finding_decide(id, actor, action, options) do
    __MODULE__.Findings.decide(:global, id, actor, action, options)
  end

  @doc "用同一规则和窗口复查两个 Worker 版本。"
  def mcp_finding_compare(id, baseline, current, window) do
    __MODULE__.Findings.compare_releases(:global, id, baseline, current, window)
  end

  @doc "预览 MCP Finding 的白名单产品内容及目标。"
  defdelegate mcp_finding_product_preview(actor, id, community, type, target_ref),
    to: __MODULE__.Mcp,
    as: :product_preview

  @doc "提交已预览且当前有权限的产品关联。"
  defdelegate mcp_finding_product_commit(actor, args), to: __MODULE__.Mcp, as: :product_commit

  @doc "批量列出平台发现相关的产品项。"
  defdelegate mcp_finding_product_links(ids), to: __MODULE__.Mcp, as: :product_links

  @doc "查询 MCP Detector 最近成功的计算时间。"
  defdelegate mcp_findings_latest_analysis(scope),
    to: __MODULE__.Findings.McpQuery,
    as: :latest_analysis

  @doc "分页读取检测任务需要的社区标识。"
  defdelegate findings_community_page(after_id, limit, now),
    to: __MODULE__.Findings,
    as: :community_page

  @doc "计算并更新指定范围内的一类发现。"
  defdelegate finding_scan(scope, detector, options), to: __MODULE__.Findings, as: :scan

  @doc "分页读取已授权范围内的发现。"
  defdelegate findings_list(scope, options \\ %{}), to: __MODULE__.Findings, as: :list

  @doc "读取已授权范围内的一项发现。"
  defdelegate finding_detail(scope, finding_id), to: __MODULE__.Findings, as: :detail

  @doc "分页读取已授权发现的证据。"
  defdelegate finding_evidence(scope, finding_id, options \\ %{}),
    to: __MODULE__.Findings,
    as: :evidence
end
