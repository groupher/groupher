import type { ResultOf } from '@graphql-typed-document-node/core'

import useTrans from '~/hooks/useTrans'

import type { monitorSourceSummaryFields } from './queries'
import useSalon from './salon/overview'

type TRun = ResultOf<typeof monitorSourceSummaryFields>['detectorRuns'][number]
const labels: Record<
  string,
  | 'monitor.detectionRunning'
  | 'monitor.detectionSucceeded'
  | 'monitor.detectionFailed'
  | 'monitor.detectionUnavailable'
  | 'monitor.detectionNotRun'
  | 'monitor.detectionExpired'
> = {
  expired: 'monitor.detectionExpired',
  never_run: 'monitor.detectionNotRun',
  running: 'monitor.detectionRunning',
  succeeded: 'monitor.detectionSucceeded',
  failed: 'monitor.detectionFailed',
  unavailable: 'monitor.detectionUnavailable',
}
const detectors: Record<
  string,
  | 'monitor.categoryTicket'
  | 'monitor.categoryCommand'
  | 'monitor.categoryInput'
  | 'monitor.categoryAuthorization'
  | 'monitor.categoryApiServer'
  | 'monitor.categoryApiExecution'
  | 'monitor.categoryApiAuthorization'
  | 'monitor.categoryApiPerformance'
> = {
  ticket_projection_failure: 'monitor.categoryTicket',
  command_pending: 'monitor.categoryCommand',
  mcp_parameter_error: 'monitor.categoryInput',
  mcp_authorization_rate: 'monitor.categoryAuthorization',
  api_server_error_rate: 'monitor.categoryApiServer',
  api_execution_failure_rate: 'monitor.categoryApiExecution',
  api_authorization_rate: 'monitor.categoryApiAuthorization',
  api_slow_request: 'monitor.categoryApiPerformance',
}

export default function DetectorRunStatus({ run, now }: { run: TRun; now: number }) {
  const s = useSalon()
  const { t, locale } = useTrans()
  const outdated =
    run.ruleVersion != null && run.attemptVersion != null && run.ruleVersion !== run.attemptVersion
  const evaluations = {
    valid: 'monitor.detectionValid',
    stale: 'monitor.detectionStale',
    expired: 'monitor.detectionExpired',
    hit: 'monitor.detectionHit',
    recovered: 'monitor.detectionRecovered',
    hold: 'monitor.detectionHold',
    insufficient: 'monitor.detectionInsufficient',
    unavailable: 'monitor.detectionUnavailable',
  } as const
  const evaluation =
    run.evaluationStatus && Object.hasOwn(evaluations, run.evaluationStatus)
      ? evaluations[run.evaluationStatus as keyof typeof evaluations]
      : undefined
  const expired =
    run.attemptStatus === 'running' && run.attemptDeadline && Date.parse(run.attemptDeadline) <= now
  const state = expired
    ? 'monitor.detectionExpired'
    : run.attemptStatus
      ? (labels[run.attemptStatus] ?? 'monitor.detectionUnknown')
      : 'monitor.detectionNotRun'
  const reason =
    run.attemptReason === 'collection_unavailable'
      ? t('monitor.dataUnavailable')
      : run.attemptReason === 'sample_coverage_incomplete'
        ? t('monitor.sampleCoverageIncomplete')
        : run.attemptReason
  return (
    <li className={s.detector}>
      <span>
        {detectors[run.detector] ? t(detectors[run.detector]) : run.detector} · {t(state)}
      </span>
      <span>
        {t('monitor.lastDetection')} ·{' '}
        {run.succeededAt ? new Date(run.succeededAt).toLocaleString(locale) : t('monitor.unknown')}
      </span>
      {evaluation && <span>{t(evaluation)}</span>}
      {outdated && <span>{t('monitor.ruleVersionChanged')}</span>}
      {run.sampleCount != null && (
        <span>
          {t('monitor.sampleCount')} · {run.sampleCount}
        </span>
      )}
      {run.attemptReason && (
        <span>
          {t('monitor.reason')} · {reason}
        </span>
      )}
    </li>
  )
}
