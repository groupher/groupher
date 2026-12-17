import type { ResultOf } from '@graphql-typed-document-node/core'

import { browserGraphQLRequest } from '~/graphql/client'
import type { observerPeriods } from '~/unit/ObserverGroups/periods'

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
} from './queries'

type Context = { accountScope: string }
type Window = {
  periods: ReturnType<typeof observerPeriods>
  anchor: string
  requestId?: string
}
type Page<Query, Key extends keyof Query> = NonNullable<Query[Key]>
type LogsPage = Page<ResultOf<typeof platformLogs>, 'pagedPlatformLogs'>
type CallsPage = Page<ResultOf<typeof communityMcpCalls>, 'pagedCommunityMcpCalls'>
type LogsEvidence = Page<ResultOf<typeof platformEvidence>, 'platformFindingEvidence'>
type CallsEvidence = Page<ResultOf<typeof communityMcpEvidence>, 'communityMcpFindingEvidence'>
type FindingList = Page<ResultOf<typeof platformFindings>, 'pagedPlatformFindings'>

export type ObservationRecord =
  | LogsPage['entries'][number]
  | CallsPage['entries'][number]
  | LogsEvidence['entries'][number]
  | CallsEvidence['entries'][number]
  | NonNullable<ResultOf<typeof platformLog>['platformLog']>
  | NonNullable<ResultOf<typeof communityMcpCall>['communityMcpCall']>

export type ObservationSource = {
  key: readonly string[]
  recordsLabel: 'mcp_insights.traces' | 'logger.events'
  recordIdLabel: 'mcp_insights.call_id' | 'observer.eventId'
  findings: (window: Window, context: Context, cursor?: string) => Promise<FindingList | null>
  finding: (
    id: string,
    context: Context,
  ) => Promise<ResultOf<typeof platformFinding>['platformFinding']>
  records: (
    window: Window,
    context: Context,
    cursor?: string,
  ) => Promise<LogsPage | CallsPage | null>
  record: (id: string, window: Window, context: Context) => Promise<ObservationRecord | null>
  evidence: (
    id: string,
    token: string,
    context: Context,
    cursor?: string,
  ) => Promise<LogsEvidence | CallsEvidence | null>
}

const logsFilter = ({ anchor, periods, requestId }: Window) => ({
  periods,
  after: new Date(Date.parse(anchor) - 30 * 86_400_000).toISOString(),
  before: anchor,
  httpRequestId: requestId,
})

const callsFilter = ({ anchor, periods, requestId }: Window) => ({
  periods,
  windowEnd: anchor,
  visibleUntil: anchor,
  windowDays: 30,
  requestId,
})

export const platformLogSource: ObservationSource = {
  key: ['global', 'logs'],
  recordsLabel: 'logger.events',
  recordIdLabel: 'observer.eventId',
  findings: async ({ periods }, context, cursor) =>
    (await browserGraphQLRequest(platformFindings, { filter: { periods }, cursor }, context))
      .pagedPlatformFindings,
  finding: async (findingId, context) =>
    (await browserGraphQLRequest(platformFinding, { findingId }, context)).platformFinding,
  records: async (window, context, cursor) =>
    (await browserGraphQLRequest(platformLogs, { filter: logsFilter(window), cursor }, context))
      .pagedPlatformLogs,
  record: async (eventId, window, context) =>
    (await browserGraphQLRequest(platformLog, { eventId, filter: logsFilter(window) }, context))
      .platformLog,
  evidence: async (findingId, snapshotToken, context, cursor) =>
    (await browserGraphQLRequest(platformEvidence, { findingId, snapshotToken, cursor }, context))
      .platformFindingEvidence,
}

/** 构造使用指定社区范围的 MCP 查询，供同一套观察界面使用。 */
export function communityMcpSource(community: string): ObservationSource {
  return {
    key: ['community', community, 'mcp'],
    recordsLabel: 'mcp_insights.traces',
    recordIdLabel: 'mcp_insights.call_id',
    findings: async ({ periods }, context, after) =>
      (await browserGraphQLRequest(communityMcpFindings, { community, periods, after }, context))
        .pagedCommunityMcpFindings,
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
    record: async (callId, window, context) =>
      (
        await browserGraphQLRequest(
          communityMcpCall,
          { community, callId, filter: callsFilter(window) },
          context,
        )
      ).communityMcpCall,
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
