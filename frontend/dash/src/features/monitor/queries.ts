import { graphql } from '~/graphql/monitor-authoring'

export const platformFindings = graphql(`
  query PagedPlatformFindings($filter: CommunityFindingFilter, $cursor: String) {
    pagedPlatformFindings(filter: $filter, cursor: $cursor) {
      total
      groups {
        period
        count
      }
      entries {
        ...MonitorFindingFields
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
        requestId
        detectedStatus
        currentStatus
        recheckedAt
      }
      endCursor
      hasNextPage
      evidenceComplete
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
        requestId
      }
      endCursor
      hasNextPage
    }
  }
`)

export const communityMcpFindings = graphql(`
  query PagedCommunityMcpFindings(
    $community: String!
    $periods: MonitorPeriods
    $period: MonitorPeriod
    $status: FindingStatus
    $sort: FindingSort
    $includeInactive: Boolean
    $component: String
    $after: String
  ) {
    pagedCommunityMcpFindings(
      community: $community
      periods: $periods
      period: $period
      status: $status
      sort: $sort
      includeInactive: $includeInactive
      component: $component
      after: $after
    ) {
      total
      groups {
        period
        count
      }
      entries {
        ...MonitorMcpFindingFields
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
        failureField
        summary {
          days
          dimension
          received
          allowed
        }
        errorCode
        requestId
      }
      endCursor
      hasNextPage
      evidenceComplete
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
      failureField
      upstreamResult
      login
      client
      clientVersion
      transport
      mcpRelease
      apiRelease
      intent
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
      snapshotToken
      visibleUntil
      retainedAfter
      windowStart
      windowEnd
      entries {
        recordId
        recordType
        requestId
        occurredAt
        completedAt
        status
        durationMs
        executionStatus
        executionErrorCount
        executionErrorClasses
        operationType
        rootFieldCount
        accessComplete
        stage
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
      snapshotToken
      visibleUntil
      retainedAfter
      windowStart
      windowEnd
      entries {
        recordId
        recordType
        requestId
        occurredAt
        completedAt
        status
        durationMs
        executionStatus
        executionErrorCount
        executionErrorClasses
        operationType
        rootFieldCount
        accessComplete
        stage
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
      requestId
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
      ...MonitorFindingFields
    }
  }
`)

export const communityMcpFinding = graphql(`
  query CommunityMcpFinding($community: String!, $findingId: ID!) {
    communityMcpFinding(community: $community, findingId: $findingId) {
      ...MonitorMcpFindingFields
    }
  }
`)

export const communityApiObservation = graphql(`
  query CommunityApiObservation(
    $community: String!
    $recordType: ApiObservationType!
    $recordId: ID!
  ) {
    communityApiObservation(community: $community, recordType: $recordType, recordId: $recordId) {
      record {
        recordId
        recordType
        requestId
        occurredAt
        completedAt
        status
        durationMs
        executionStatus
        executionErrorCount
        executionErrorClasses
        operationType
        rootFieldCount
        accessComplete
        stage
        action
        result
        reason
      }
      relatedRequest {
        recordId
        recordType
        requestId
        occurredAt
        completedAt
        status
        durationMs
        executionStatus
        executionErrorCount
        executionErrorClasses
        operationType
        rootFieldCount
        accessComplete
      }
      relatedDecisions {
        total
        windowStart
        windowEnd
        visibleUntil
        retainedAfter
        snapshotToken
        endCursor
        hasNextPage
        entries {
          recordId
          recordType
          requestId
          occurredAt
          stage
          action
          result
          reason
        }
      }
    }
  }
`)

export const platformApiObservation = graphql(`
  query PlatformApiObservation($recordType: ApiObservationType!, $recordId: ID!) {
    platformApiObservation(recordType: $recordType, recordId: $recordId) {
      record {
        recordId
        recordType
        requestId
        occurredAt
        completedAt
        status
        durationMs
        executionStatus
        executionErrorCount
        executionErrorClasses
        operationType
        rootFieldCount
        accessComplete
        stage
        action
        result
        reason
      }
      relatedRequest {
        recordId
        recordType
        requestId
        occurredAt
        completedAt
        status
        durationMs
        executionStatus
        executionErrorCount
        executionErrorClasses
        operationType
        rootFieldCount
        accessComplete
      }
      relatedDecisions {
        total
        windowStart
        windowEnd
        visibleUntil
        retainedAfter
        snapshotToken
        endCursor
        hasNextPage
        entries {
          recordId
          recordType
          requestId
          occurredAt
          stage
          action
          result
          reason
        }
      }
    }
  }
`)

export const communityApiStats = graphql(`
  query CommunityApiStats(
    $community: String!
    $filter: ApiObservationFilter!
    $buckets: [ApiTimeBucketInput!]
    $slowThresholdMs: Int
  ) {
    communityApiStats(
      community: $community
      filter: $filter
      buckets: $buckets
      slowThresholdMs: $slowThresholdMs
    ) {
      total
      p95DurationMs
      httpSamples
      serverErrors
      executionSamples
      executionFailures
      succeeded
      partialFailed
      failed
      notExecuted
      unknown
      durationSamples
      slowRequests
      serverErrorRate {
        numerator
        denominator
        ratioPpm
        state
        reasons
      }
      executionFailureRate {
        numerator
        denominator
        ratioPpm
        state
        reasons
      }
      slowRequestRate {
        numerator
        denominator
        ratioPpm
        state
        reasons
      }
      authorizationRate {
        numerator
        denominator
        ratioPpm
        state
        reasons
      }
      coverage {
        supported
        state
        reportScope
        coverageFrom
        coveredFrom
        coveredUntil
        reasons
      }
      stages {
        stage
        total
        allowed
        denied
        rejectionRate {
          numerator
          denominator
          ratioPpm
          state
          reasons
        }
      }
      recordType
      slowThresholdMs
      snapshotToken
      windowStart
      windowEnd
      visibleUntil
      retainedAfter
      buckets {
        windowStart
        windowEnd
        total
        observedTotal
        metrics {
          total
          p95DurationMs
          httpSamples
          serverErrors
          executionSamples
          executionFailures
          succeeded
          partialFailed
          failed
          notExecuted
          unknown
          durationSamples
          slowRequests
          serverErrorRate {
            numerator
            denominator
            ratioPpm
            state
            reasons
          }
          executionFailureRate {
            numerator
            denominator
            ratioPpm
            state
            reasons
          }
          slowRequestRate {
            numerator
            denominator
            ratioPpm
            state
            reasons
          }
          authorizationRate {
            numerator
            denominator
            ratioPpm
            state
            reasons
          }
          coverage {
            supported
            state
            reportScope
            coverageFrom
            coveredFrom
            coveredUntil
            reasons
          }
          stages {
            stage
            total
            allowed
            denied
            rejectionRate {
              numerator
              denominator
              ratioPpm
              state
              reasons
            }
          }
        }
      }
    }
  }
`)

export const platformApiStats = graphql(`
  query PlatformApiStats(
    $filter: ApiObservationFilter!
    $buckets: [ApiTimeBucketInput!]
    $slowThresholdMs: Int
  ) {
    platformApiStats(filter: $filter, buckets: $buckets, slowThresholdMs: $slowThresholdMs) {
      total
      p95DurationMs
      httpSamples
      serverErrors
      executionSamples
      executionFailures
      succeeded
      partialFailed
      failed
      notExecuted
      unknown
      durationSamples
      slowRequests
      serverErrorRate {
        numerator
        denominator
        ratioPpm
        state
        reasons
      }
      executionFailureRate {
        numerator
        denominator
        ratioPpm
        state
        reasons
      }
      slowRequestRate {
        numerator
        denominator
        ratioPpm
        state
        reasons
      }
      authorizationRate {
        numerator
        denominator
        ratioPpm
        state
        reasons
      }
      coverage {
        supported
        state
        reportScope
        coverageFrom
        coveredFrom
        coveredUntil
        reasons
      }
      stages {
        stage
        total
        allowed
        denied
        rejectionRate {
          numerator
          denominator
          ratioPpm
          state
          reasons
        }
      }
      recordType
      slowThresholdMs
      snapshotToken
      windowStart
      windowEnd
      visibleUntil
      retainedAfter
      buckets {
        windowStart
        windowEnd
        total
        observedTotal
        metrics {
          total
          p95DurationMs
          httpSamples
          serverErrors
          executionSamples
          executionFailures
          succeeded
          partialFailed
          failed
          notExecuted
          unknown
          durationSamples
          slowRequests
          serverErrorRate {
            numerator
            denominator
            ratioPpm
            state
            reasons
          }
          executionFailureRate {
            numerator
            denominator
            ratioPpm
            state
            reasons
          }
          slowRequestRate {
            numerator
            denominator
            ratioPpm
            state
            reasons
          }
          authorizationRate {
            numerator
            denominator
            ratioPpm
            state
            reasons
          }
          coverage {
            supported
            state
            reportScope
            coverageFrom
            coveredFrom
            coveredUntil
            reasons
          }
          stages {
            stage
            total
            allowed
            denied
            rejectionRate {
              numerator
              denominator
              ratioPpm
              state
              reasons
            }
          }
        }
      }
    }
  }
`)

export const monitorFindingFields = graphql(`
  fragment MonitorFindingFields on CommunityFinding {
    findingId
    source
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
    createdAt
    computedAt
    active
    status
    evaluationStatus
    sampleCount
    lastConfirmedAt
    firstSeenAt
    lastSeenAt
    windowFrom
    windowUntil
    ingestedBefore
    reason
    component
    detector
    occurrences
    ratioPpm
    metrics
  }
`)
export const monitorApiObservationFields = graphql(`
  fragment MonitorApiObservationFields on ApiObservation {
    recordId
    recordType
    requestId
    occurredAt
    completedAt
    status
    durationMs
    executionStatus
    executionErrorCount
    executionErrorClasses
    operationType
    rootFieldCount
    accessComplete
    stage
    action
    result
    reason
  }
`)
export const monitorSourceSummaryFields = graphql(`
  fragment MonitorSourceSummaryFields on MonitorSourceSummary {
    source
    sourceHealth {
      state
      verified
      reportScope
      observedSince
      lastFailureAt
      reason
    }
    activeTotal
    recentFindings {
      ...MonitorFindingFields
    }
    detectorRuns {
      detector
      attemptStatus
      attemptId
      attemptSequence
      ruleVersion
      attemptVersion
      attemptReason
      evaluationStatus
      sampleCount
      attemptStartedAt
      attemptDeadline
      attemptFinishedAt
      attemptFrom
      attemptUntil
      attemptIngestedBefore
      completedFrom
      completedUntil
      completedIngestedBefore
      succeededAt
    }
    runtime {
      info
      warning
      error
      succeeded
      rejected
      failed
      unavailable
      unknown
      successSamples
      successRatioPpm
      total
      windowStart
      windowEnd
      visibleUntil
      p95DurationMs
      coverage {
        supported
        state
        reportScope
        coverageFrom
        coveredFrom
        coveredUntil
        reasons
      }
      serverErrorRate {
        numerator
        denominator
        ratioPpm
        state
        reasons
      }
      executionFailureRate {
        numerator
        denominator
        ratioPpm
        state
        reasons
      }
      authorizationRate {
        numerator
        denominator
        ratioPpm
        state
        reasons
      }
      slowRequestRate {
        numerator
        denominator
        ratioPpm
        state
        reasons
      }
    }
  }
`)

export const communityLogsSummary = graphql(`
  query CommunityLogsSummary($community: String!, $from: DateTime!, $until: DateTime!) {
    communityLogsSummary(community: $community, from: $from, until: $until) {
      ...MonitorSourceSummaryFields
    }
  }
`)

export const communityLogsFindingGroups = graphql(`
  query CommunityLogsFindingGroups($community: String!, $filter: CommunityFindingFilter) {
    communityLogsFindingGroups(community: $community, filter: $filter) {
      total
      groups {
        period
        count
      }
    }
  }
`)

export const communityMcpSummary = graphql(`
  query CommunityMcpSummary($community: String!, $from: DateTime!, $until: DateTime!) {
    communityMcpSummary(community: $community, from: $from, until: $until) {
      ...MonitorSourceSummaryFields
    }
  }
`)

export const communityMcpFindingGroups = graphql(`
  query CommunityMcpFindingGroups($community: String!, $filter: CommunityFindingFilter) {
    communityMcpFindingGroups(community: $community, filter: $filter) {
      total
      groups {
        period
        count
      }
    }
  }
`)

export const communityApiSummary = graphql(`
  query CommunityApiSummary($community: String!, $from: DateTime!, $until: DateTime!) {
    communityApiSummary(community: $community, from: $from, until: $until) {
      ...MonitorSourceSummaryFields
    }
  }
`)

export const communityApiFindingGroups = graphql(`
  query CommunityApiFindingGroups($community: String!, $filter: CommunityFindingFilter) {
    communityApiFindingGroups(community: $community, filter: $filter) {
      total
      groups {
        period
        count
      }
    }
  }
`)

export const pagedCommunityApiFindings = graphql(`
  query PagedCommunityApiFindings(
    $community: String!
    $filter: CommunityFindingFilter
    $cursor: String
  ) {
    pagedCommunityApiFindings(community: $community, filter: $filter, cursor: $cursor) {
      total
      groups {
        period
        count
      }
      entries {
        ...MonitorFindingFields
      }
      hasNextPage
      endCursor
    }
  }
`)

export const communityApiFinding = graphql(`
  query CommunityApiFinding($community: String!, $findingId: ID!) {
    communityApiFinding(community: $community, findingId: $findingId) {
      ...MonitorFindingFields
    }
  }
`)

export const communityApiFindingEvidence = graphql(`
  query CommunityApiFindingEvidence(
    $community: String!
    $findingId: ID!
    $snapshotToken: String!
    $cursor: String
  ) {
    communityApiFindingEvidence(
      community: $community
      findingId: $findingId
      snapshotToken: $snapshotToken
      cursor: $cursor
    ) {
      entries {
        ...MonitorApiObservationFields
        detectedAt
        recheckedAt
        detectedRecord {
          ...MonitorApiObservationFields
        }
      }
      evidenceExpired
      retainedAfter
      hasNextPage
      endCursor
    }
  }
`)

export const platformLogsSummary = graphql(`
  query PlatformLogsSummary($from: DateTime!, $until: DateTime!) {
    platformLogsSummary(from: $from, until: $until) {
      ...MonitorSourceSummaryFields
    }
  }
`)

export const platformLogsFindingGroups = graphql(`
  query PlatformLogsFindingGroups($filter: CommunityFindingFilter) {
    platformLogsFindingGroups(filter: $filter) {
      total
      groups {
        period
        count
      }
    }
  }
`)

export const platformMcpSummary = graphql(`
  query PlatformMcpSummary($from: DateTime!, $until: DateTime!) {
    platformMcpSummary(from: $from, until: $until) {
      ...MonitorSourceSummaryFields
    }
  }
`)

export const platformMcpFindingGroups = graphql(`
  query PlatformMcpFindingGroups($filter: CommunityFindingFilter) {
    platformMcpFindingGroups(filter: $filter) {
      total
      groups {
        period
        count
      }
    }
  }
`)

export const platformApiSummary = graphql(`
  query PlatformApiSummary($from: DateTime!, $until: DateTime!) {
    platformApiSummary(from: $from, until: $until) {
      ...MonitorSourceSummaryFields
    }
  }
`)

export const platformApiFindingGroups = graphql(`
  query PlatformApiFindingGroups($filter: CommunityFindingFilter) {
    platformApiFindingGroups(filter: $filter) {
      total
      groups {
        period
        count
      }
    }
  }
`)

export const pagedPlatformApiFindings = graphql(`
  query PagedPlatformApiFindings($filter: CommunityFindingFilter, $cursor: String) {
    pagedPlatformApiFindings(filter: $filter, cursor: $cursor) {
      total
      groups {
        period
        count
      }
      entries {
        ...MonitorFindingFields
      }
      hasNextPage
      endCursor
    }
  }
`)

export const platformApiFinding = graphql(`
  query PlatformApiFinding($findingId: ID!) {
    platformApiFinding(findingId: $findingId) {
      ...MonitorFindingFields
    }
  }
`)

export const platformApiFindingEvidence = graphql(`
  query PlatformApiFindingEvidence($findingId: ID!, $snapshotToken: String!, $cursor: String) {
    platformApiFindingEvidence(
      findingId: $findingId
      snapshotToken: $snapshotToken
      cursor: $cursor
    ) {
      entries {
        ...MonitorApiObservationFields
        detectedAt
        recheckedAt
        detectedRecord {
          ...MonitorApiObservationFields
        }
      }
      evidenceExpired
      retainedAfter
      hasNextPage
      endCursor
    }
  }
`)

export const monitorMcpFindingFields = graphql(`
  fragment MonitorMcpFindingFields on McpFinding {
    findingId
    source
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
    createdAt
    computedAt
    active
    status
    evaluationStatus
    sampleCount
    lastConfirmedAt
    firstSeenAt
    lastSeenAt
    windowFrom
    windowUntil
    ingestedBefore
    reason
    component
    detector
    occurrences
    ratioPpm
    metrics
  }
`)
