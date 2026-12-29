import type { ResultOf } from '@graphql-typed-document-node/core'
import { createElement, type ReactNode } from 'react'

import { browserGraphQLRequest } from '~/graphql/client'
import {
  communityFinding,
  communityFindingEvidence,
  communityLog,
  pagedCommunityFindings,
  pagedCommunityLogs,
} from '~/schemas/pages/logger'
import { localDayBoundary } from '~/unit/MonitorGroups/periods'

import CommunityLogRecordFilters from './CommunityLogRecordFilters'
import { findingFilter, type TFindingWindow, type TFindingSource } from './finding-source'
import LogEvidenceContext from './LogEvidenceContext'
import LogRecordDetails from './LogRecordDetails'
import LogRecordFilters from './LogRecordFilters'
import McpRecordDetails from './McpRecordDetails'
import McpRecordFilters from './McpRecordFilters'
import {
  communityMcpCall,
  communityMcpCalls,
  communityMcpEvidence,
  communityMcpFinding,
  communityMcpFindings,
  platformEvidence,
  platformFinding,
  platformFindings,
  platformLog,
  platformLogs,
  platformLogsFindingGroups,
  communityLogsFindingGroups,
  communityMcpFindingGroups,
} from './queries'
import type { ObservationSearch } from './search'

type Context = { accountScope: string }
type Window = TFindingWindow &
  Pick<
    ObservationSearch,
    'requestId' | 'day' | 'login' | 'level' | 'component' | 'tool' | 'result' | 'failureStage'
  >
type Page<Query, Key extends keyof Query> = NonNullable<Query[Key]>
type LogsPage = Page<ResultOf<typeof platformLogs>, 'pagedPlatformLogs'>
type CommunityLogsPage = Page<ResultOf<typeof pagedCommunityLogs>, 'pagedCommunityLogs'>
type CallsPage = Page<ResultOf<typeof communityMcpCalls>, 'pagedCommunityMcpCalls'>
type LogsEvidence = Page<ResultOf<typeof platformEvidence>, 'platformFindingEvidence'>
type CallsEvidence = Page<ResultOf<typeof communityMcpEvidence>, 'communityMcpFindingEvidence'>

export type ObservationRecord =
  | NonNullable<
      ResultOf<typeof communityFindingEvidence>['communityFindingEvidence']
    >['entries'][number]
  | CommunityLogsPage['entries'][number]
  | NonNullable<ResultOf<typeof communityLog>['communityLog']>
  | LogsPage['entries'][number]
  | CallsPage['entries'][number]
  | LogsEvidence['entries'][number]
  | CallsEvidence['entries'][number]
  | NonNullable<ResultOf<typeof platformLog>['platformLog']>
  | NonNullable<ResultOf<typeof communityMcpCall>['communityMcpCall']>

export type ObservationFinding = NonNullable<ResultOf<typeof platformFinding>['platformFinding']>

type RecordViewOptions = {
  tab: string
  onTab: (tab: string) => void
  onRelated: (id: string) => void
}

const logIdentity = (record: ObservationRecord) => ('eventId' in record ? record.eventId : '')
const logTitle = (record: ObservationRecord) => ('event' in record ? record.event : '')
const logView = (record: ObservationRecord, options: RecordViewOptions) =>
  'eventId' in record ? createElement(LogRecordDetails, { record, ...options }) : null
const mcpIdentity = (record: ObservationRecord) => ('callId' in record ? record.callId : '')
const mcpTitle = (record: ObservationRecord) => ('tool' in record ? record.tool : '')
const mcpView = (record: ObservationRecord, options: RecordViewOptions) =>
  'callId' in record ? createElement(McpRecordDetails, { record, ...options }) : null

export type ObservationSource = TFindingSource<ObservationRecord> & {
  recordIdentity: (record: ObservationRecord) => string
  recordTitle: (record: ObservationRecord) => string
  renderRecord: (record: ObservationRecord, options: RecordViewOptions) => ReactNode
  renderFilters: (
    search: ObservationSearch,
    onSearch: (search: ObservationSearch) => void,
  ) => ReactNode
  recordsLabel: 'mcp_insights.traces' | 'logger.events'
  recordIdLabel: 'mcp_insights.call_id' | 'monitor.eventId'
  records: (
    window: Window,
    context: Context,
    cursor?: string,
  ) => Promise<LogsPage | CommunityLogsPage | CallsPage | null>
  record: (id: string, window: Window, context: Context) => Promise<ObservationRecord | null>
}

const logsFilter = ({ anchor, periods, requestId, day, login, level, component }: Window) => ({
  periods,
  after: day ? localDayBoundary(day) : new Date(Date.parse(anchor) - 30 * 86_400_000).toISOString(),
  before: day ? localDayBoundary(day, 1) : anchor,
  requestId,
  login,
  level,
  component,
})

const callsFilter = ({
  anchor,
  periods,
  requestId,
  day,
  login,
  tool,
  result,
  failureStage,
}: Window) => ({
  periods,
  windowStart: day ? localDayBoundary(day) : undefined,
  windowEnd: day
    ? new Date(Math.min(Date.parse(localDayBoundary(day, 1)), Date.parse(anchor))).toISOString()
    : anchor,
  visibleUntil: anchor,
  windowDays: day ? undefined : 30,
  requestId,
  login,
  tool,
  result,
  failureStage,
})

export const platformLogSource: ObservationSource = {
  key: ['global', 'logs'],
  renderFilters: (search, onSearch) =>
    createElement(LogRecordFilters, {
      key: JSON.stringify([search.level, search.component, search.login]),
      search,
      onSearch,
    }),
  recordIdentity: logIdentity,
  recordTitle: logTitle,
  renderRecord: logView,
  evidenceIdentity: logIdentity,
  evidenceTitle: logTitle,
  renderEvidenceContext: (entry) =>
    'detectedStatus' in entry ? createElement(LogEvidenceContext, { entry }) : null,
  recordsLabel: 'logger.events',
  recordIdLabel: 'monitor.eventId',
  groups: async (window, context) =>
    (
      await browserGraphQLRequest(
        platformLogsFindingGroups,
        { filter: findingFilter(window, false) },
        context,
      )
    ).platformLogsFindingGroups,
  findings: async (window, context, cursor) =>
    (
      await browserGraphQLRequest(
        platformFindings,
        { filter: findingFilter(window), cursor },
        context,
      )
    ).pagedPlatformFindings,
  finding: async (findingId, context) =>
    (await browserGraphQLRequest(platformFinding, { findingId }, context)).platformFinding,
  records: async (window, context, cursor) =>
    (await browserGraphQLRequest(platformLogs, { filter: logsFilter(window), cursor }, context))
      .pagedPlatformLogs,
  record: async (eventId, _window, context) =>
    (await browserGraphQLRequest(platformLog, { eventId }, context)).platformLog,
  evidence: async (findingId, snapshotToken, context, cursor) =>
    (await browserGraphQLRequest(platformEvidence, { findingId, snapshotToken, cursor }, context))
      .platformFindingEvidence,
}

/** 构造使用指定社区范围的 MCP 查询，供同一套观察界面使用。 */
export function communityMcpSource(community: string): ObservationSource {
  return {
    key: ['community', community, 'mcp'],
    renderFilters: (search, onSearch) =>
      createElement(McpRecordFilters, {
        key: JSON.stringify([search.tool, search.result, search.failureStage, search.login]),
        search,
        onSearch,
      }),
    recordIdentity: mcpIdentity,
    recordTitle: mcpTitle,
    renderRecord: mcpView,
    evidenceIdentity: mcpIdentity,
    evidenceTitle: mcpTitle,
    recordsLabel: 'mcp_insights.traces',
    recordIdLabel: 'mcp_insights.call_id',
    groups: async (window, context) =>
      (
        await browserGraphQLRequest(
          communityMcpFindingGroups,
          { community, filter: findingFilter(window, false) },
          context,
        )
      ).communityMcpFindingGroups,
    findings: async (window, context, after) =>
      (
        await browserGraphQLRequest(
          communityMcpFindings,
          { community, ...findingFilter(window), after },
          context,
        )
      ).pagedCommunityMcpFindings,
    finding: async (findingId, context) =>
      (await browserGraphQLRequest(communityMcpFinding, { community, findingId }, context))
        .communityMcpFinding,
    records: async (window, context, after) =>
      (
        await browserGraphQLRequest(
          communityMcpCalls,
          { community, filter: callsFilter(window), after },
          context,
        )
      ).pagedCommunityMcpCalls,
    record: async (callId, _window, context) =>
      (await browserGraphQLRequest(communityMcpCall, { community, callId }, context))
        .communityMcpCall,
    evidence: async (findingId, snapshotToken, context, after) =>
      (
        await browserGraphQLRequest(
          communityMcpEvidence,
          { community, findingId, snapshotToken, after },
          context,
        )
      ).communityMcpFindingEvidence,
  }
}

/** 社区 Logs 和平台 Logs 使用相同视图协议，查询仍分别执行与鉴权。 */
export function communityLogSource(community: string): ObservationSource {
  return {
    key: ['community', community, 'logs'],
    renderFilters: (search, onSearch) =>
      createElement(CommunityLogRecordFilters, {
        key: JSON.stringify([search.level, search.component, search.login]),
        community,
        search,
        onSearch,
      }),
    recordIdentity: logIdentity,
    recordTitle: logTitle,
    renderRecord: logView,
    evidenceIdentity: logIdentity,
    evidenceTitle: logTitle,
    renderEvidenceContext: (entry) =>
      'detectedStatus' in entry ? createElement(LogEvidenceContext, { entry }) : null,
    recordsLabel: 'logger.events',
    recordIdLabel: 'monitor.eventId',
    groups: async (window, context) =>
      (
        await browserGraphQLRequest(
          communityLogsFindingGroups,
          { community, filter: findingFilter(window, false) },
          context,
        )
      ).communityLogsFindingGroups,
    findings: async (window, context, cursor) =>
      (
        await browserGraphQLRequest(
          pagedCommunityFindings,
          { community, filter: findingFilter(window), cursor },
          context,
        )
      ).pagedCommunityFindings,
    finding: async (findingId, context) =>
      (await browserGraphQLRequest(communityFinding, { community, findingId }, context))
        .communityFinding,
    records: async (window, context, cursor) =>
      (
        await browserGraphQLRequest(
          pagedCommunityLogs,
          { community, filter: logsFilter(window), cursor },
          context,
        )
      ).pagedCommunityLogs,
    record: async (eventId, _window, context) =>
      (await browserGraphQLRequest(communityLog, { community, eventId }, context)).communityLog,
    evidence: async (findingId, snapshotToken, context, cursor) =>
      (
        await browserGraphQLRequest(
          communityFindingEvidence,
          { community, findingId, snapshotToken, cursor },
          context,
        )
      ).communityFindingEvidence,
  }
}
