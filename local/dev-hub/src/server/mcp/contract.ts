import type { Tool } from '@modelcontextprotocol/sdk/types.js'

import type { Query } from './types.ts'

const opaque = { type: 'string', pattern: '^[a-zA-Z0-9_-]{12,96}$' }
const run = {
  verificationId: { type: 'string', pattern: '^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$' },
  attempt: { type: 'integer', minimum: 1, maximum: 999999999 },
  history: { type: 'boolean', description: '显式读取本树历史。离线时必填 true。' },
}
const filter = {
  runner: { type: 'string', enum: ['compile', 'exunit', 'vitest', 'sql', 'system', 'e2e'] },
  businessId: { type: 'string', pattern: '^[a-zA-Z0-9][a-zA-Z0-9_.:-]{0,127}$' },
}
const serviceId = { type: 'string', pattern: '^[a-zA-Z0-9][a-zA-Z0-9_-]{0,63}$' }
const paging = {
  page: { ...opaque, description: '上页 next，须沿用原查询条件。' },
  limit: { type: 'integer', minimum: 1, maximum: 50, default: 10 },
}
function tool(name: string, description: string, properties: Record<string, unknown>): Tool {
  return {
    name,
    description: description + ' 无证据时报告缺口，不触发规划或执行。',
    inputSchema: {
      type: 'object',
      properties: { ...properties, ...paging },
      additionalProperties: false,
    },
    annotations: {
      readOnlyHint: true,
      destructiveHint: false,
      idempotentHint: true,
      openWorldHint: false,
    },
  }
}

/** 仅登记四个本地只读工具，所有查询复用相同的输入约束。 */
export const tools = [
  tool('devhub_status', '哪些验证正在进行？查看已核验的本树服务健康和活动验证。指定服务可查依赖和指标。', {
    serviceId,
    windowMs: { type: 'integer', minimum: 1, maximum: 3600000 },
  }),
  tool(
    'devhub_verification',
    '最早失败的是哪个步骤？查验证进度、首败与剩余缺口，按 verificationId 与 attempt 固定尝试。多轮先选一轮。after 沿用原筛选和 cursor。单轮翻页和追踪请带上返回的运行 ID 和尝试号。',
    {
      ...run,
      ...filter,
      status: {
        type: 'string',
        enum: [
          'passed',
          'failed',
          'blocked',
          'running',
          'planned',
          'missing',
          'skipped',
          'excluded',
          'cancelled',
          'unknown',
          'incomplete',
        ],
      },
      after: opaque,
      waitMs: { type: 'integer', minimum: 0, maximum: 5000 },
    },
  ),
  tool(
    'devhub_impact',
    '这条测试为什么入选？变更影响哪些测试，哪些优先执行？只查已有计划的优先原因、选测证据及业务归属。file 仅匹配计划内仓库相对路径。',
    {
      ...run,
      ...filter,
      entryId: opaque,
      file: { type: 'string', pattern: '^[a-zA-Z0-9_.@/-]{1,240}$' },
      depth: { type: 'integer', minimum: 0, maximum: 4 },
    },
  ),
  tool(
    'devhub_diagnostics',
    '断言实际得到什么值？查询失败的预期值与实际值，未采集时只报告执行状态。按服务或固定尝试查脱敏错误。传入首败的 errorId 和相同尝试可定位原因。',
    { ...run, serviceId, errorId: opaque },
  ),
]

/** 拒绝未声明字段及身份不完整的引用，不把输入附在错误里。 */
export function validate(name: string, input: unknown): Query | null {
  const properties = tools.find((t) => t.name === name)?.inputSchema.properties
  if (!properties || !input || typeof input !== 'object' || Array.isArray(input)) return null
  for (const [key, value] of Object.entries(input)) {
    if (!Object.hasOwn(properties, key)) return null
    const rule = properties[key] as {
      type: string
      pattern?: string
      enum?: string[]
      minimum: number
      maximum: number
    }
    if (rule.type === 'integer') {
      if (
        typeof value !== 'number' ||
        !Number.isSafeInteger(value) ||
        value < rule.minimum ||
        value > rule.maximum
      )
        return null
    } else if (rule.type === 'boolean') {
      if (typeof value !== 'boolean') return null
    } else if (
      typeof value !== 'string' ||
      (rule.pattern && !new RegExp(rule.pattern).test(value)) ||
      (rule.enum && !rule.enum.includes(value))
    )
      return null
  }
  const q = input as Query
  if (
    Boolean(q.verificationId) !== Boolean(q.attempt) ||
    (q.serviceId && (q.verificationId || q.history !== undefined)) ||
    (q.windowMs !== undefined && !q.serviceId) ||
    (q.waitMs !== undefined && !q.after) ||
    (q.after && (!q.attempt || q.page)) ||
    (q.errorId && !q.serviceId && !q.attempt) ||
    (q.entryId && !q.attempt) ||
    (q.file && (q.entryId || q.runner || q.businessId)) ||
    (q.file && q.file.split('/').some((part) => ['', '.', '..'].includes(part)))
  )
    return null
  return q
}
