import { graphql } from '~/graphql/monitor-authoring'

export const pagedCommunityLogs = graphql(`
  query PagedCommunityLogs($community: String!, $filter: CommunityLogFilter, $cursor: String) {
    pagedCommunityLogs(community: $community, filter: $filter, cursor: $cursor) {
      entries {
        eventId
        occurredAt
        component
        event
        level
        outcome
        requestId
        operationRef
        jobId
        attempt
        phase
        durationMs
        errorCode
      }
      retainedAfter
      groups {
        period
        count
      }
      hasNextPage
      endCursor
    }
  }
`)

export const communityLogStats = graphql(`
  query CommunityLogStats($community: String!, $filter: CommunityLogFilter) {
    communityLogStats(community: $community, filter: $filter) {
      retainedAfter
      buckets {
        day
        info
        warning
        error
      }
    }
  }
`)

export const communityLog = graphql(`
  query CommunityLog($community: String!, $eventId: ID!, $filter: CommunityLogFilter) {
    communityLog(community: $community, eventId: $eventId, filter: $filter) {
      relatedEvents {
        eventId
        occurredAt
        event
        phase
        outcome
        durationMs
        errorCode
      }
      inputs {
        changeId
        ticketId
        operationRef
      }
      eventId
      occurredAt
      component
      event
      level
      outcome
      requestId
      operationRef
      jobId
      attempt
      phase
      durationMs
      errorCode
    }
  }
`)

export const pagedCommunityFindings = graphql(`
  query PagedCommunityFindings(
    $community: String!
    $filter: CommunityFindingFilter
    $cursor: String
  ) {
    pagedCommunityFindings(community: $community, filter: $filter, cursor: $cursor) {
      entries {
        ...MonitorFindingFields
      }
      total
      groups {
        period
        count
      }
      hasNextPage
      endCursor
    }
  }
`)

export const communityFinding = graphql(`
  query CommunityFinding($community: String!, $findingId: ID!) {
    communityFinding(community: $community, findingId: $findingId) {
      ...MonitorFindingFields
    }
  }
`)

export const communityFindingEvidence = graphql(`
  query CommunityFindingEvidence(
    $community: String!
    $findingId: ID!
    $snapshotToken: String!
    $filter: CommunityFindingEvidenceFilter
    $cursor: String
  ) {
    communityFindingEvidence(
      community: $community
      findingId: $findingId
      snapshotToken: $snapshotToken
      filter: $filter
      cursor: $cursor
    ) {
      evidenceComplete
      evidenceExpired
      hasNextPage
      endCursor
      entries {
        eventId
        occurredAt
        component
        event
        level
        outcome
        phase
        errorCode
        operationRef
        requestId
        jobId
        attempt
        detectedStatus
        currentStatus
        recheckedAt
        inputs {
          ticketId
          operationRef
          currentStatus
        }
      }
    }
  }
`)
