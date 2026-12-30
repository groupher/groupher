import type { VerificationDetail, VerificationProducer } from '@shared/verification'

const labels: Record<string, string> = {
  passed: '通过',
  failed: '失败',
  incomplete: '未完成',
  unknown: '未知',
  blocked: '阻塞',
  cancelled: '已取消',
  canceled: '已取消',
  skipped: '跳过',
  excluded: '排除',
  running: '运行中',
  finished: '已结束',
  planned: '已计划，未执行',
  current: '当前版本',
  stale: '已过期',
  'missing-report': '缺报告',
  'missing-steps': '缺必要步骤',
  'invalid-sample': '无效采样',
  'missing-key': '缺执行结果',
  'cleanup-required': '待清理',
  'not-requested': '未请求',
  'deep-pagination-scheduled-only': '深分页仅定时执行',
  'resource-conflict': '资源冲突',
  'dirty-checkout': '工作区有变更',
  'runner-exit': '执行器退出异常',
  'unknown-exit': '退出状态未知',
  'unknown-result': '结果未知',
  'untrusted-version': '版本不可核验',
  'ambiguous-key': '执行键无法区分',
  'invalid-retry': '重试无效',
  execution: '用例失败',
  'system-gap': 'System 缺口',
  budget: '预算超限',
  'outside-plan': '计划外',
  'empty-selection': '空选择',
  'empty-plan': '空计划',
  'no-required-checks': '缺必需检查',
  'duplicate-shard': '重复分片',
  'conflicting-shard': '分片冲突',
  'identity-mismatch': '身份不匹配',
  'binding-mismatch': '运行绑定不匹配',
  warning: '警告',
  incomparable: '不可比',
  start: '启动',
  progress: '执行中',
  heartbeat: '心跳',
  finish: '结束',
}

/** 显示已知状态，保留原始原因编码。 */
export function label(code: string) {
  return labels[code] ?? code
}

/** 保留零耗时，缺少计时证据时显示未知。 */
export function duration(ms?: number | null) {
  if (ms == null) return '未知'
  return ms >= 1000 ? (ms / 1000).toFixed(2) + ' s' : Number(ms.toFixed(2)) + ' ms'
}

/** 以原生终局和计划身份核算进度，排除额外执行、重复身份及不可信证据。 */
export function outcome(snapshot: VerificationDetail['snapshot'], producer: VerificationProducer) {
  const issues = snapshot.reasons.filter((issue) => issue.producerId === producer.producerId)
  const uncertain = snapshot.reasons.some(
    (issue) =>
      issue.status === 'unknown' &&
      (!issue.producerId || issue.producerId === producer.producerId) &&
      !issue.key,
  )
  const invalid = new Set(
    issues.filter((issue) => issue.status === 'unknown').map((issue) => issue.key),
  )
  const failed = new Set(
    snapshot.failures
      .filter((issue) => issue.producerId === producer.producerId && issue.code === 'execution')
      .map((issue) => issue.key),
  )
  const units = producer.executions.filter((unit) => !unit.extra && !invalid.has(unit.key))
  const passed = units.filter((unit) => unit.attempts.at(-1)?.status === 'passed').length
  const failures = units.filter(
    (unit) => failed.has(unit.key) && unit.attempts.at(-1)?.status === 'failed',
  ).length
  return { passed, failures, uncertain: uncertain || producer.verdict === 'unknown' }
}

/** 格式化判定原因及脱敏引用。 */
export function issueText(issue: VerificationDetail['snapshot']['reasons'][number]) {
  return [
    issue.producerId,
    label(issue.code),
    issue.reason && label(issue.reason),
    issue.id,
    issue.key,
    issue.retry == null ? null : '重试 ' + issue.retry,
    issue.exitCode == null ? null : '退出码 ' + issue.exitCode,
    issue.errorRef,
  ]
    .filter(Boolean)
    .join(' · ')
}
