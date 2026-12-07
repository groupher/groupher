import { graphql } from '~/graphql/authoring'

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
        httpRequestId
        operationRef
        jobId
        attempt
        phase
        durationMs
        errorCode
      }
      retainedAfter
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
      httpRequestId
      operationRef
      jobId
      attempt
      phase
      durationMs
      errorCode
    }
  }
`)
