import type {
  ApiAccessStage,
  ApiExecutionStatus,
  FindingSort,
  FindingStatus,
  MonitorPeriod,
} from '~/graphql/generated/enums'
import { validDay } from '~/unit/MonitorGroups/periods'

export type ObservationSearch = {
  view?: 'findings' | 'records'
  period?: MonitorPeriod
  findingSort?: FindingSort
  findingStatus?: FindingStatus
  history?: boolean
  level?: 'info' | 'warning' | 'error'
  component?: 'command' | 'ticket_projection'
  tool?: string
  result?: string
  failureStage?: string
  login?: string
  status?: number
  executionStatus?: ApiExecutionStatus
  minDurationMs?: number
  operationType?: string
  stage?: ApiAccessStage
  action?: string
  reason?: string
  cursor?: string
  findingId?: string
  evidenceCursor?: string
  recordId?: string
  requestId?: string
  recordType?: 'REQUESTS' | 'DECISIONS'
  anchor?: string
  day?: string
  recordTab?: 'overview' | 'raw' | 'related'
  evidenceScroll?: number
  returnRecordId?: string
  recordParents?: string[]
  recordScroll?: number
  recordFocusId?: string
  recordTrail?: {
    id: string
    type: 'REQUESTS' | 'DECISIONS'
    scroll?: number
    focusId?: string
    tab?: 'overview' | 'raw' | 'related'
  }[]
  detailRecordType?: 'REQUESTS' | 'DECISIONS'
}

const text = (value: unknown, limit: number) =>
  typeof value === 'string' && value.trim().length <= limit ? value.trim() || undefined : undefined

const integer = (value: unknown, minimum: number, maximum: number) => {
  const number =
    typeof value === 'number'
      ? value
      : typeof value === 'string' && /^\d+$/.test(value)
        ? Number(value)
        : NaN
  return Number.isSafeInteger(number) && number >= minimum && number <= maximum ? number : undefined
}

const uuid = (value: unknown) => {
  const candidate = text(value, 36)
  return candidate && /^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/i.test(candidate)
    ? candidate.toLowerCase()
    : undefined
}

/** 读取来源浏览器的路由状态，并限制游标、标识和固定时间窗。 */
export function validateObservationSearch(
  input: unknown,
  source?: 'api',
): ObservationSearch | undefined {
  if (!input || typeof input !== 'object' || Array.isArray(input)) return undefined
  const row = input as Record<string, unknown>
  const anchor = text(row.anchor, 32)
  const timestamp = anchor ? Date.parse(anchor) : NaN

  return {
    view: row.view === 'records' ? 'records' : 'findings',
    period: ['TODAY', 'YESTERDAY', 'PAST_WEEK', 'PAST_MONTH', 'EARLIER', 'UNKNOWN'].includes(
      String(row.period),
    )
      ? (row.period as MonitorPeriod)
      : undefined,
    findingSort:
      row.findingSort === 'OCCURRENCES' || row.findingSort === 'RATIO' ? row.findingSort : 'RECENT',
    findingStatus:
      row.findingStatus === 'RESOLVED' || row.findingStatus === 'IGNORED'
        ? row.findingStatus
        : 'OPEN',
    history: row.history === true,
    level:
      row.level === 'info' || row.level === 'warning' || row.level === 'error'
        ? row.level
        : undefined,
    component:
      row.component === 'command' || row.component === 'ticket_projection'
        ? row.component
        : undefined,
    tool: text(row.tool, 128),
    result: text(row.result, 128),
    failureStage: text(row.failureStage, 128),
    login: text(row.login, 128),
    status: source === 'api' ? integer(row.status, 100, 599) : undefined,
    executionStatus:
      source === 'api' &&
      ['SUCCEEDED', 'PARTIAL_FAILED', 'FAILED', 'NOT_EXECUTED', 'UNKNOWN'].includes(
        String(row.executionStatus),
      )
        ? (row.executionStatus as ApiExecutionStatus)
        : undefined,
    minDurationMs: source === 'api' ? integer(row.minDurationMs, 0, 2_147_483_647) : undefined,
    operationType: source === 'api' ? text(row.operationType, 128) : undefined,
    stage:
      source === 'api' &&
      [
        'ORIGIN_VALIDATION',
        'CREDENTIAL_AUTHENTICATION',
        'OPERATION_ADMISSION',
        'FIELD_AUTHORIZATION',
      ].includes(String(row.stage))
        ? (row.stage as ApiAccessStage)
        : undefined,
    action: source === 'api' ? text(row.action, 128) : undefined,
    reason: source === 'api' ? text(row.reason, 128) : undefined,
    cursor: text(row.cursor, 2048),
    findingId: uuid(row.findingId),
    evidenceCursor: text(row.evidenceCursor, 2048),
    recordId: source === 'api' ? text(row.recordId, 128) : uuid(row.recordId),
    detailRecordType:
      source === 'api' &&
      (row.detailRecordType === 'REQUESTS' || row.detailRecordType === 'DECISIONS')
        ? row.detailRecordType
        : undefined,
    recordType:
      source === 'api' ? (row.recordType === 'DECISIONS' ? 'DECISIONS' : 'REQUESTS') : undefined,
    requestId: text(row.requestId, 128),
    day: validDay(row.day),
    evidenceScroll:
      typeof row.evidenceScroll === 'number' &&
      Number.isFinite(row.evidenceScroll) &&
      row.evidenceScroll >= 0 &&
      row.evidenceScroll <= 10_000_000
        ? row.evidenceScroll
        : undefined,
    returnRecordId: source === 'api' ? text(row.returnRecordId, 128) : uuid(row.returnRecordId),
    recordScroll:
      source === 'api' &&
      typeof row.recordScroll === 'number' &&
      Number.isFinite(row.recordScroll) &&
      row.recordScroll >= 0 &&
      row.recordScroll <= 10_000_000
        ? row.recordScroll
        : undefined,
    recordFocusId: source === 'api' ? text(row.recordFocusId, 128) : undefined,
    recordParents: Array.isArray(row.recordParents)
      ? row.recordParents.slice(-8).flatMap((value) => {
          const id = source === 'api' ? text(value, 128) : uuid(value)
          return id ? [id] : []
        })
      : undefined,
    recordTab: row.recordTab === 'raw' || row.recordTab === 'related' ? row.recordTab : 'overview',
    recordTrail:
      source === 'api' && Array.isArray(row.recordTrail)
        ? row.recordTrail.slice(-8).flatMap((item) => {
            if (!item || typeof item !== 'object') return []
            const id = text(item.id, 128)
            return id && (item.type === 'REQUESTS' || item.type === 'DECISIONS')
              ? [
                  {
                    id,
                    type: item.type as 'REQUESTS' | 'DECISIONS',
                    scroll:
                      typeof item.scroll === 'number' &&
                      Number.isFinite(item.scroll) &&
                      item.scroll >= 0 &&
                      item.scroll <= 10_000_000
                        ? item.scroll
                        : undefined,
                    focusId: text(item.focusId, 128),
                    tab:
                      item.tab === 'raw' || item.tab === 'related'
                        ? item.tab
                        : ('overview' as const),
                  },
                ]
              : []
          })
        : undefined,
    anchor:
      Number.isFinite(timestamp) && timestamp > 0 ? new Date(timestamp).toISOString() : undefined,
  }
}
