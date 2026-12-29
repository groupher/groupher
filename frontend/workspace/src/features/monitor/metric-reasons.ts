import type { ApiMetricReason } from '~/graphql/generated/enums'
import type { TTransKey } from '~/spec'

/** API 指标不可用原因与双语文案一一对应，未知结果不转成零。 */
export const metricReasonLabels: Record<ApiMetricReason, TTransKey> = {
  PRODUCER_TOPOLOGY_UNVERIFIED: 'monitor.reasonProducerTopology',
  PRODUCER_UNREACHABLE: 'monitor.reasonProducerUnreachable',
  PRODUCER_PROTOCOL_INVALID: 'monitor.reasonProducerProtocol',
  PRODUCER_COVERAGE_STARTED_LATE: 'monitor.reasonProducerCoverage',
  PRODUCER_DELIVERY_PENDING: 'monitor.reasonProducerPending',
  PRODUCER_DELIVERY_FAILED: 'monitor.reasonProducerFailed',
  NOT_OBSERVED: 'monitor.reasonNotObserved',
  WINDOW_NOT_OBSERVED: 'monitor.reasonWindowNotObserved',
  RETENTION_TRUNCATED: 'monitor.reasonRetentionTruncated',
  COVERAGE_STARTED_LATE: 'monitor.reasonCoverageStartedLate',
  HEALTH_HISTORY_TRUNCATED: 'monitor.reasonHealthHistoryTruncated',
  COLLECTION_FAILED: 'monitor.reasonCollectionFailed',
  ATTRIBUTION_UNAVAILABLE: 'monitor.reasonAttributionUnavailable',
  INVALID_COLLECTOR_TOPOLOGY: 'monitor.reasonInvalidCollectorTopology',
  COLLECTOR_NODES_MISSING: 'monitor.reasonCollectorNodesMissing',
  COLLECTOR_TOPOLOGY_UNVERIFIED: 'monitor.reasonCollectorTopologyUnverified',
  COLLECTOR_UNREACHABLE: 'monitor.reasonCollectorUnreachable',
  COLLECTOR_ENVIRONMENT_MISMATCH: 'monitor.reasonCollectorEnvironmentMismatch',
  COLLECTOR_PROTOCOL_INVALID: 'monitor.reasonCollectorProtocolInvalid',
  INCOMPLETE_REQUESTS: 'monitor.reasonIncompleteRequests',
  UNKNOWN_HTTP_STATUS: 'monitor.reasonUnknownHttpStatus',
  UNKNOWN_EXECUTION_RESULT: 'monitor.reasonUnknownExecutionResult',
  MISSING_DURATION: 'monitor.reasonMissingDuration',
  INCOMPLETE_FIELD_DECISIONS: 'monitor.reasonIncompleteFieldDecisions',
  UNKNOWN_STAGE: 'monitor.reasonUnknownStage',
  DENIED_ONLY_STAGE: 'monitor.reasonDeniedOnlyStage',
}
