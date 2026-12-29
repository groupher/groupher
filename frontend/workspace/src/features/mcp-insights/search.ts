import { validDay } from '~/unit/MonitorGroups/periods'

import { type ObservationSearch, validateObservationSearch } from '../monitor/search'

const traceKeys = [
  'tool',
  'result',
  'failureStage',
  'failureField',
  'errorCode',
  'requestId',
  'login',
  'communitySlug',
  'client',
  'transport',
  'intent',
  'mcpRelease',
  'apiRelease',
] as const

const sorts = ['RECENT', 'OCCURRENCES', 'RATIO'] as const
export type FindingSort = (typeof sorts)[number]
export const insightViews = [
  'findings',
  'overview',
  'traces',
  'tools',
  'feedback',
  'logs',
  'api',
] as const
export const findingStatuses = ['OPEN', 'RESOLVED', 'IGNORED'] as const
export type FindingStatus = (typeof findingStatuses)[number]
export const findingCategories = ['mcp_parameter_error', 'mcp_authorization_rate'] as const
type FindingCategory = (typeof findingCategories)[number]

type TraceKey = (typeof traceKeys)[number]
type Window = { windowStart?: string; windowEnd?: string; visibleUntil?: string }
type TraceFilter = Partial<Record<TraceKey, string>> &
  Window & { missingFailureField?: boolean; windowDays?: number }

export type InsightSearch = TraceFilter & {
  lang?: 'en' | 'zh'
  observation?: ObservationSearch
  view?: (typeof insightViews)[number]
  callId?: string
  traceCursor?: string
  findingId?: string
  findingTool?: string
  findingDetector?: FindingCategory
  findingSort?: FindingSort
  findingStatus?: FindingStatus | 'ALL'
  history?: boolean
  findingCursor?: string
  findingDay?: string
  findingFrom?: string
  findingUntil?: string
  traceDay?: string
  evidenceCursor?: string
  evidenceLogin?: string
  evidenceCommunity?: string
  evidenceRequestId?: string
  historyEvidence?: boolean
  reviewEvidence?: boolean
  feedbackCursor?: string
  feedbackCategory?: string
  baselineRelease?: string
  currentRelease?: string
}

export type ChangeSearch = (patch: Partial<InsightSearch>, replace?: boolean) => void

const clean = (input: unknown, size = 128) =>
  typeof input === 'string' && input.trim().length <= size ? input.trim() || undefined : undefined

const date = (input: unknown) => {
  if (
    typeof input !== 'string' ||
    !/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?Z$/.test(input)
  ) {
    return undefined
  }

  return Number.isFinite(Date.parse(input)) ? input : undefined
}

const truthy = (input: unknown) => (input === true || input === 'true' ? true : undefined)
const uuid = (input: unknown) => {
  const id = clean(input, 36)
  return id && /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(id) ? id : undefined
}

/** 校验当前平台页面在 URL 中使用的视图、筛选、窗口和分页位置。 */
export function validateInsightSearch(input: Record<string, unknown>): InsightSearch {
  return {
    lang: input.lang === 'en' || input.lang === 'zh' ? input.lang : undefined,
    ...Object.fromEntries(traceKeys.map((key) => [key, clean(input[key])])),
    observation: validateObservationSearch(
      input.observation,
      input.view === 'api' ? 'api' : undefined,
    ),
    view: insightViews.find((value) => value === input.view) ?? 'findings',
    callId: uuid(input.callId),
    traceCursor: clean(input.traceCursor, 2048),
    findingId: uuid(input.findingId),
    findingTool: clean(input.findingTool),
    findingDetector: findingCategories.find((value) => value === input.findingDetector),
    findingSort: sorts.find((value) => value === input.findingSort),
    findingStatus:
      input.findingStatus === 'ALL'
        ? 'ALL'
        : findingStatuses.find((value) => value === input.findingStatus),
    history: truthy(input.history),
    findingDay: validDay(input.findingDay),
    findingFrom: validDay(input.findingFrom),
    findingUntil: validDay(input.findingUntil),
    traceDay: validDay(input.traceDay),
    findingCursor: clean(input.findingCursor, 2048),
    evidenceCursor: clean(input.evidenceCursor, 2048),
    evidenceLogin: clean(input.evidenceLogin),
    evidenceCommunity: clean(input.evidenceCommunity),
    evidenceRequestId: clean(input.evidenceRequestId),
    historyEvidence: truthy(input.historyEvidence),
    reviewEvidence: truthy(input.reviewEvidence),
    feedbackCursor: clean(input.feedbackCursor, 2048),
    feedbackCategory: clean(input.feedbackCategory),
    baselineRelease: clean(input.baselineRelease),
    currentRelease: clean(input.currentRelease),
    windowDays: [1, 7, 30].find((days) => days === Number(input.windowDays)),
    windowStart: date(input.windowStart),
    windowEnd: date(input.windowEnd),
    visibleUntil: date(input.visibleUntil),
    missingFailureField: truthy(input.missingFailureField),
  }
}

/** 只发送 Traces GraphQL 合同支持的维度和时间字段。 */
export const traceFilter = (search: InsightSearch): TraceFilter => ({
  ...Object.fromEntries(traceKeys.map((key) => [key, search[key]])),
  missingFailureField: search.failureField ? undefined : search.missingFailureField,
  windowDays: search.windowEnd ? undefined : search.windowDays,
  windowStart: search.windowStart,
  windowEnd: search.windowEnd,
  visibleUntil: search.visibleUntil,
})

/** 提取分页或详情链接共用的固定调用窗口。 */
export const windowFrom = (data: Window): Window => ({
  windowStart: data.windowStart,
  windowEnd: data.windowEnd,
  visibleUntil: data.visibleUntil,
})

export type FindingWindow = {
  component: string
  detector: string
  metrics: unknown
  windowFrom: string
  windowUntil: string
  ingestedBefore: string
}

/** 用原检测的窗口、命中条件和公开证据筛选打开对应调用。 */
export function traceFromFinding(
  finding: FindingWindow,
  search: InsightSearch,
  callId?: string,
): Partial<InsightSearch> {
  const metrics =
    finding.metrics && typeof finding.metrics === 'object'
      ? (finding.metrics as Record<string, unknown>)
      : {}
  const failureField = clean(metrics.failure_field)

  return {
    ...Object.fromEntries(traceKeys.map((key) => [key, undefined])),
    view: 'traces',
    callId,
    traceCursor: undefined,
    tool: finding.component,
    result: 'rejected',
    failureStage: clean(metrics.failure_stage),
    failureField,
    missingFailureField: metrics.failure_stage === 'parameter' && !failureField ? true : undefined,
    errorCode: clean(metrics.error_code),
    login: search.evidenceLogin,
    communitySlug: search.evidenceCommunity,
    requestId: search.evidenceRequestId,
    windowDays: undefined,
    feedbackCursor: undefined,
    windowStart: finding.windowFrom,
    windowEnd: finding.windowUntil,
    visibleUntil: finding.ingestedBefore,
  }
}

/** 选择由服务端时间解析的新窗口。 */
export const relativeWindow = (windowDays: number): Window & { windowDays: number } => ({
  windowDays,
  windowStart: undefined,
  windowEnd: undefined,
  visibleUntil: undefined,
})
