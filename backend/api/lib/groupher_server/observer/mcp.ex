defmodule GroupherServer.Observer.Mcp do
  @moduledoc """
  托管 MCP 调用摘要和平台 Traces 的领域入口。

      Observer -> Mcp.Workflow -> 调用写入、读取与留存
  """

  alias __MODULE__.{Feedback, Product, Workflow}

  @doc "保存 Worker 摘要，重复 call_id 保留首次提交。"
  defdelegate record(attrs), to: Workflow

  @doc "按原筛选条件分页读取平台调用。"
  defdelegate page(actor, filters, opts), to: Workflow

  @doc "在同一权限、时间窗和筛选下取得调用详情。"
  defdelegate read(actor, call_id, filters), to: Workflow

  @doc "分批清理超出明细留存期的调用。"
  defdelegate prune(cutoff, limit), to: Workflow

  @doc "检查请求身份当前的全局 MCP Insights 权限。"
  defdelegate authorize(actor), to: Workflow

  @doc "检查平台用户的 MCP Insights 管理权限。"
  defdelegate authorize_manage(actor), to: Workflow

  @doc "保存同主体的固定类别反馈。"
  defdelegate feedback_record(attrs), to: Feedback, as: :record

  @doc "读取平台反馈分页。"
  defdelegate feedback_page(actor, filters, opts), to: Workflow

  @doc "汇总平台调用和工具指标。"
  defdelegate overview(actor, filters), to: Workflow

  @doc "预览经过目标社区授权的 CMS 关联。"
  defdelegate product_preview(actor, finding_id, community, product_type, target_ref),
    to: Product,
    as: :preview

  @doc "确认预览并重复安全地提交所选 CMS 关联。"
  defdelegate product_commit(actor, args), to: Product, as: :commit

  @doc "批量读取已授权的 MCP 发现关联。"
  defdelegate product_links(finding_ids), to: Product, as: :links_for
end
