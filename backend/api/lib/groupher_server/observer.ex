defmodule GroupherServer.Observer do
  @moduledoc """
  持久化诊断事件、逐条检查输入与读取审计。

  调用方验证资源和操作者权限，并提供可信类型和身份完成读写。

      Authorized caller -> Observer -> diagnostics or Findings
  """

  alias __MODULE__.Diagnostics

  @doc "保存一条诊断事件。相同事件标识重投时返回原记录。"
  defdelegate diagnostic_record(attrs), to: Diagnostics, as: :record

  @doc "在 Ticket 确认事务内原子保存事件与逐条关联。"
  defdelegate ticket_projection_record(attrs, inputs),
    to: Diagnostics,
    as: :record_ticket_projection

  @doc "使用调用方已验证的社区权限读取诊断列表、统计或详情。"
  defdelegate diagnostic_read(community_id, actor_id, action, filter), to: Diagnostics, as: :read

  @doc "记录已执行的社区诊断读取及筛选。"
  defdelegate diagnostic_read_audit(community_id, actor_id, action, filter, outcome),
    to: Diagnostics,
    as: :audit

  @doc "记录一次领域拒绝的诊断读取。"
  defdelegate diagnostic_read_denied(community_id, actor_id, action, filter),
    to: Diagnostics,
    as: :read_denied

  @doc "分别按事件与读取审计的留存截止点清理一批诊断数据。"
  defdelegate diagnostics_prune(event_cutoff, audit_cutoff, limit), to: Diagnostics, as: :prune

  @doc "记录一次已认证的社区 API HTTP 请求。"
  defdelegate record_community_api_request(attrs),
    to: __MODULE__.CredentialAccess,
    as: :record_api_request

  @doc "保存可信入口的单次凭据访问决策。"
  defdelegate record_credential_access(attrs), to: __MODULE__.CredentialAccess, as: :record

  @doc "写入托管 MCP 工具调用的白名单摘要。"
  defdelegate mcp_call_record(attrs), to: __MODULE__.Mcp, as: :record

  @doc "按全局权限查询托管 MCP 调用。"
  defdelegate mcp_calls_page(actor, filters, opts), to: __MODULE__.Mcp, as: :page

  @doc "读取匹配当前视图的托管 MCP 调用。"
  defdelegate mcp_call(actor, call_id, filters), to: __MODULE__.Mcp, as: :read

  @doc "分批清理过期 MCP 调用。"
  defdelegate mcp_calls_prune(cutoff, limit), to: __MODULE__.Mcp, as: :prune

  @doc "校验平台 MCP Insights 的全局读取权限。"
  defdelegate mcp_insights_access(actor), to: __MODULE__.Mcp, as: :authorize

  @doc "检查平台用户的 MCP Insights 管理权限。"
  defdelegate mcp_insights_manage(actor), to: __MODULE__.Mcp, as: :authorize_manage

  @doc "保存托管 Worker 提交的可信反馈。"
  defdelegate mcp_feedback_record(attrs), to: __MODULE__.Mcp, as: :feedback_record

  @doc "分页读取按固定窗口筛选的平台反馈。"
  defdelegate mcp_feedback_page(actor, filters, opts), to: __MODULE__.Mcp, as: :feedback_page

  @doc "读取平台调用和工具的同窗口汇总。"
  defdelegate mcp_insights_overview(actor, filters), to: __MODULE__.Mcp, as: :overview

  @doc "提交平台 MCP 发现处置并核对预期版本。"
  def mcp_finding_decide(id, actor_id, action, options) do
    __MODULE__.Findings.decide(:global, id, actor_id, action, options)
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
  defdelegate mcp_findings_latest_analysis(),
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
