import type { ReactNode } from 'react'

import type { FindingSort, FindingStatus, MonitorPeriod } from '~/graphql/generated/enums'
import type { monitorPeriods } from '~/unit/MonitorGroups/periods'

import type { ObservationFinding } from './sources'

export type TFindingContext = { accountScope: string }
export type TFindingWindow = {
  anchor: string
  periods: ReturnType<typeof monitorPeriods>
  period?: MonitorPeriod
  status?: FindingStatus
  sort?: FindingSort
  includeInactive?: boolean
  component?: string
}
export type TFindingGroups = { total: number; groups: { period: MonitorPeriod; count: number }[] }
export type TFindingPage = {
  total: number
  groups: { period: MonitorPeriod; count: number }[]
  entries: ObservationFinding[]
  endCursor: string | null
  hasNextPage: boolean
}
export type TEvidencePage<TEntry> = {
  entries: TEntry[]
  endCursor: string | null
  hasNextPage: boolean
  evidenceExpired: boolean
  evidenceComplete?: boolean
  retainedAfter?: string
}
export type TFindingSource<TEntry extends { occurredAt: string }> = {
  key: readonly string[]
  groups: (window: TFindingWindow, context: TFindingContext) => Promise<TFindingGroups | null>
  findings: (
    window: TFindingWindow,
    context: TFindingContext,
    cursor?: string,
  ) => Promise<TFindingPage | null>
  finding: (id: string, context: TFindingContext) => Promise<ObservationFinding | null>
  evidence: (
    id: string,
    token: string,
    context: TFindingContext,
    cursor?: string,
  ) => Promise<TEvidencePage<TEntry> | null>
  evidenceIdentity: (entry: TEntry) => string
  evidenceTitle: (entry: TEntry) => string
  renderEvidenceContext?: (entry: TEntry) => ReactNode
}

/** 统一问题筛选合同；全量组计数明确排除所选分组。 */
export function findingFilter(window: TFindingWindow, grouped = true) {
  return {
    periods: window.periods,
    period: grouped ? window.period : undefined,
    status: window.status,
    sort: window.sort,
    includeInactive: window.includeInactive,
    component: window.component,
  }
}
