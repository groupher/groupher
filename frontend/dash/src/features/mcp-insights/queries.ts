import { graphql } from '~/graphql/monitor-authoring'

export const mcpTraces = graphql(`
  query PlatformMcpTraces($filter: McpCallFilter, $first: Int, $after: String) {
    pagedMcpCalls(filter: $filter, first: $first, after: $after) {
      entries {
        callId
        requestId
        tool
        occurredAt
        durationMs
        result
        failureStage
        failureField
        errorCode
        login
        communitySlug
      }
      groups {
        period
        count
      }
      hasNextPage
      endCursor
      retainedAfter
      windowStart
      windowEnd
      visibleUntil
      latestReceivedAt
    }
  }
`)

export const mcpTrace = graphql(`
  query PlatformMcpTrace($callId: ID!, $filter: McpCallFilter) {
    mcpCall(callId: $callId, filter: $filter) {
      callId
      requestId
      tool
      occurredAt
      insertedAt
      durationMs
      result
      failureStage
      failureField
      errorCode
      upstreamResult
      login
      communitySlug
      client
      clientVersion
      transport
      intent
      summary {
        days
        dimension
        received
        allowed
      }
      mcpRelease
      apiRelease
    }
  }
`)

export const mcpFindings = graphql(`
  query PlatformMcpFindings(
    $component: String
    $detector: String
    $status: FindingStatus
    $includeInactive: Boolean
    $sort: FindingSort
    $periods: MonitorPeriods
    $from: DateTime
    $until: DateTime
    $first: Int
    $after: String
  ) {
    pagedMcpFindings(
      component: $component
      detector: $detector
      status: $status
      includeInactive: $includeInactive
      sort: $sort
      periods: $periods
      from: $from
      until: $until
      first: $first
      after: $after
    ) {
      entries {
        findingId
        period
        createdAt
        severity
        category
        impact {
          count
          unit
          unknown
        }
        component
        detector
        reason
        title
        active
        status
        recurrenceAt
        occurrences
        ratioPpm
        metrics
        firstSeenAt
        lastSeenAt
      }
      groups {
        period
        count
      }
      hasNextPage
      endCursor
      latestAnalyzedAt
    }
  }
`)

export const mcpFinding = graphql(`
  query PlatformMcpFinding($findingId: ID!) {
    mcpFinding(findingId: $findingId) {
      snapshotToken
      findingId
      createdAt
      severity
      category
      impact {
        count
        unit
        unknown
      }
      component
      detector
      computedAt
      reason
      title
      active
      status
      statusVersion
      dispositionAt
      dispositionRelease
      recurrenceAt
      recurrenceRelease
      recurrenceFrom
      recurrenceUntil
      recurrenceIngestedBefore
      productLinks {
        productType
        communitySlug
        targetRef
        href
        insertedAt
      }
      occurrences
      ratioPpm
      metrics
      firstSeenAt
      lastSeenAt
      windowFrom
      windowUntil
      ingestedBefore
    }
  }
`)

export const mcpInsightsOverview = graphql(`
  query PlatformMcpInsightsOverview($filter: McpCallFilter) {
    mcpInsightsOverview(filter: $filter) {
      windowStart
      windowEnd
      visibleUntil
      latestReceivedAt
      latestAnalyzedAt
      total
      succeeded
      rejected
      failed
      unavailable
      unknown
      distinctUsers
      distinctCommunities
      p95DurationMs
      tools {
        tool
        total
        succeeded
        rejected
        failed
        unavailable
        unknown
        p95DurationMs
      }
    }
  }
`)

export const mcpFeedback = graphql(`
  query PlatformMcpFeedback(
    $filter: McpCallFilter
    $category: String
    $first: Int
    $after: String
  ) {
    pagedMcpFeedback(filter: $filter, category: $category, first: $first, after: $after) {
      eligibleCalls
      feedbackCalls
      entries {
        callId
        category
        tool
        occurredAt
      }
      hasNextPage
      endCursor
      windowStart
      windowEnd
      visibleUntil
    }
  }
`)

export const updateMcpFindingStatus = graphql(`
  mutation UpdatePlatformMcpFindingStatus(
    $findingId: ID!
    $status: FindingStatus!
    $expectedVersion: Int!
    $release: String
  ) {
    updateMcpFindingStatus(
      findingId: $findingId
      status: $status
      expectedVersion: $expectedVersion
      release: $release
    ) {
      findingId
      status
      statusVersion
    }
  }
`)

export const mcpFindingComparison = graphql(`
  query PlatformMcpFindingVersionComparison(
    $findingId: ID!
    $baselineRelease: String!
    $currentRelease: String!
  ) {
    mcpFindingVersionComparison(
      findingId: $findingId
      baselineRelease: $baselineRelease
      currentRelease: $currentRelease
    ) {
      windowStart
      windowEnd
      visibleUntil
      baseline {
        release
        samples
        occurrences
        ratioPpm
        thresholdMet
        evidenceStatus
      }
      current {
        release
        samples
        occurrences
        ratioPpm
        thresholdMet
        evidenceStatus
      }
    }
  }
`)

export const previewMcpFindingProductLink = graphql(`
  query PreviewPlatformMcpFindingProductLink(
    $findingId: ID!
    $community: String!
    $productType: McpFindingProductType!
    $targetRef: String
  ) {
    previewMcpFindingProductLink(
      findingId: $findingId
      community: $community
      productType: $productType
      targetRef: $targetRef
    ) {
      title
      body
      previewToken
    }
  }
`)

export const commitMcpFindingProductLink = graphql(`
  mutation CommitPlatformMcpFindingProductLink(
    $findingId: ID!
    $community: String!
    $productType: McpFindingProductType!
    $targetRef: String
    $commandId: ID!
    $previewToken: String!
  ) {
    commitMcpFindingProductLink(
      findingId: $findingId
      community: $community
      productType: $productType
      targetRef: $targetRef
      commandId: $commandId
      previewToken: $previewToken
    ) {
      targetRef
      href
    }
  }
`)

export const mcpEvidence = graphql(`
  query PlatformMcpFindingEvidence(
    $findingId: ID!
    $snapshotToken: String!
    $filter: McpFindingEvidenceFilter
    $review: Boolean
    $history: Boolean
    $first: Int
    $after: String
  ) {
    mcpFindingEvidence(
      snapshotToken: $snapshotToken
      findingId: $findingId
      filter: $filter
      review: $review
      history: $history
      first: $first
      after: $after
    ) {
      entries {
        callId
        tool
        occurredAt
        failureStage
        failureField
        errorCode
        login
        communitySlug
        mcpRelease
      }
      hasNextPage
      endCursor
      evidenceComplete
      evidenceExpired
      retainedAfter
      windowStart
      windowEnd
      visibleUntil
      mcpRelease
    }
  }
`)
