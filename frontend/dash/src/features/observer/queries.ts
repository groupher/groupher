import { graphql } from '~/graphql/observer-authoring'

export const platformFindings = graphql(`
  query PagedPlatformFindings($filter: CommunityFindingFilter, $cursor: String) {
    pagedPlatformFindings(filter: $filter, cursor: $cursor) {
      groups {
        period
        count
      }
      entries {
        findingId
        title
        snapshotToken
        period
        category
        severity
        impact {
          count
          unit
          unknown
        }
        firstSeenAt
        lastSeenAt
      }
      endCursor
      hasNextPage
    }
  }
`)

export const platformEvidence = graphql(`
  query PlatformFindingEvidence($findingId: ID!, $snapshotToken: String!, $cursor: String) {
    platformFindingEvidence(findingId: $findingId, snapshotToken: $snapshotToken, cursor: $cursor) {
      entries {
        eventId
        occurredAt
        event
        component
        level
        outcome
        errorCode
        httpRequestId
      }
      endCursor
      hasNextPage
      evidenceExpired
    }
  }
`)

export const platformLogs = graphql(`
  query PagedPlatformLogs($filter: CommunityLogFilter, $cursor: String) {
    pagedPlatformLogs(filter: $filter, cursor: $cursor) {
      groups {
        period
        count
      }
      entries {
        eventId
        communityId
        occurredAt
        event
        component
        level
        outcome
        errorCode
        httpRequestId
      }
      endCursor
      hasNextPage
    }
  }
`)

export const communityMcpFindings = graphql(`
  query PagedCommunityMcpFindings($community: String!, $periods: ObserverPeriods, $after: String) {
    pagedCommunityMcpFindings(community: $community, periods: $periods, after: $after) {
      groups {
        period
        count
      }
      entries {
        findingId
        title
        snapshotToken
        period
        category
        severity
        impact {
          count
          unit
          unknown
        }
        firstSeenAt
        lastSeenAt
      }
      endCursor
      hasNextPage
    }
  }
`)

export const communityMcpEvidence = graphql(`
  query CommunityMcpFindingEvidence(
    $community: String!
    $findingId: ID!
    $snapshotToken: String!
    $after: String
  ) {
    communityMcpFindingEvidence(
      community: $community
      findingId: $findingId
      snapshotToken: $snapshotToken
      after: $after
    ) {
      entries {
        callId
        occurredAt
        tool
        result
        failureStage
        errorCode
        requestId
      }
      endCursor
      hasNextPage
      evidenceExpired
    }
  }
`)

export const communityMcpCalls = graphql(`
  query PagedCommunityMcpCalls($community: String!, $filter: McpCallFilter, $after: String) {
    pagedCommunityMcpCalls(community: $community, filter: $filter, after: $after) {
      groups {
        period
        count
      }
      entries {
        callId
        occurredAt
        tool
        result
        failureStage
        errorCode
        requestId
        durationMs
      }
      endCursor
      hasNextPage
    }
  }
`)

export const communityMcpCall = graphql(`
  query CommunityMcpCall($community: String!, $callId: ID!, $filter: McpCallFilter) {
    communityMcpCall(community: $community, callId: $callId, filter: $filter) {
      callId
      occurredAt
      tool
      result
      failureStage
      errorCode
      requestId
      durationMs
      summary {
        days
        dimension
        received
        allowed
      }
    }
  }
`)

export const platformApiEvents = graphql(`
  query PagedPlatformApiEvents($filter: ApiObservationFilter!, $cursor: String) {
    pagedPlatformApiEvents(filter: $filter, cursor: $cursor) {
      total
      entries {
        requestId
        occurredAt
        status
        durationMs
        action
        result
        reason
      }
      endCursor
      hasNextPage
    }
  }
`)

export const communityApiEvents = graphql(`
  query PagedCommunityApiEvents(
    $community: String!
    $filter: ApiObservationFilter!
    $cursor: String
  ) {
    pagedCommunityApiEvents(community: $community, filter: $filter, cursor: $cursor) {
      total
      entries {
        requestId
        occurredAt
        status
        durationMs
        action
        result
        reason
      }
      endCursor
      hasNextPage
    }
  }
`)

export const platformLog = graphql(`
  query PlatformLog($eventId: ID!, $filter: CommunityLogFilter) {
    platformLog(eventId: $eventId, filter: $filter) {
      eventId
      communityId
      occurredAt
      event
      component
      level
      outcome
      errorCode
      httpRequestId
      relatedEvents {
        eventId
        occurredAt
        event
        level
        outcome
      }
      inputs {
        ticketId
        operationRef
      }
    }
  }
`)

export const platformFinding = graphql(`
  query PlatformLogFinding($findingId: ID!) {
    platformFinding(findingId: $findingId) {
      findingId
      title
      snapshotToken
      category
      severity
      impact {
        count
        unit
        unknown
      }
      firstSeenAt
      lastSeenAt
      reason
    }
  }
`)

export const communityMcpFinding = graphql(`
  query CommunityMcpFinding($community: String!, $findingId: ID!) {
    communityMcpFinding(community: $community, findingId: $findingId) {
      findingId
      title
      snapshotToken
      category
      severity
      impact {
        count
        unit
        unknown
      }
      firstSeenAt
      lastSeenAt
      reason
    }
  }
`)
