import type { TTransKey } from '~/spec'

const generatedTitles = {
  ticket_projection_failure: { text: 'Ticket 投影持续失败', key: 'monitor.titleTicketProjection' },
  command_pending: { text: '命令结果长时间未确认', key: 'monitor.titleCommandPending' },
  mcp_parameter_error: { text: '参数错误集中', key: 'monitor.titleMcpParameter' },
  mcp_authorization_rate: { text: '授权拒绝率上升', key: 'monitor.titleMcpAuthorization' },
  api_server_error_rate: { text: 'API 服务端错误率异常', key: 'monitor.titleApiServer' },
  api_execution_failure_rate: { text: 'API 执行失败率异常', key: 'monitor.titleApiExecution' },
  api_authorization_rate: { text: 'API 字段授权拒绝率异常', key: 'monitor.titleApiAuthorization' },
  api_slow_request: { text: 'API 慢请求比例异常', key: 'monitor.titleApiSlow' },
} as const

/** 仅本地化已知检测器的固定生成模板，保留工具名、技术分组和自定义业务标题。 */
export function findingTitle(
  finding: { title: string; detector: string; component: string; reason: string },
  t: (key: TTransKey) => string,
) {
  if (!Object.hasOwn(generatedTitles, finding.detector)) return finding.title
  const detector = finding.detector as keyof typeof generatedTitles
  const template = generatedTitles[detector]
  if (detector.startsWith('mcp_'))
    return finding.title === `${finding.component} ${template.text}`
      ? `${finding.component} · ${t(template.key)}`
      : finding.title
  if (detector.startsWith('api_'))
    return finding.title === `${template.text} · ${finding.reason}`
      ? `${t(template.key)} · ${finding.reason}`
      : finding.title
  return finding.title === template.text ? t(template.key) : finding.title
}
