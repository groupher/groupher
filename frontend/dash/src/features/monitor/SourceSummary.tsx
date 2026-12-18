import { skipToken, useQuery } from '@tanstack/react-query'

import useTrans from '~/hooks/useTrans'
import { Link } from '~/platform'
import useAccount from '~/stores/account/hooks'
import Button from '~/ui/Buttons/Button'

import DetectorRunStatus from './DetectorRunStatus'
import { findingTitle } from './finding-title'
import MetricReasons from './MetricReasons'
import useSalon from './salon/overview'
import SourceHealthStatus from './SourceHealthStatus'
import type { TSummarySource } from './summary-sources'

export default function SourceSummary({
  source,
  from,
  until,
  now,
}: {
  source: TSummarySource
  from: string
  until: string
  now: number
}) {
  const s = useSalon()
  const { t, locale } = useTrans()
  const { accountScope } = useAccount()
  const query = useQuery({
    queryKey: ['monitor', 'summary', source.href, accountScope, from, until],
    queryFn: accountScope ? () => source.load(from, until, { accountScope }) : skipToken,
    refetchInterval: 60_000,
  })
  const summary = query.data
  return (
    <section className={s.section} aria-label={t(source.label)}>
      <header className={s.header}>
        <h2 className={s.title}>
          <Link navigation='router' href={source.href}>
            {t(source.label)}
          </Link>
        </h2>
        {summary && (
          <Link navigation='router' href={source.href} className={s.link}>
            {t('monitor.activeFindings')} · {Intl.NumberFormat(locale).format(summary.activeTotal)}{' '}
            ›
          </Link>
        )}
      </header>
      {query.isPending && <p className={s.note}>{t('logger.loading')}</p>}
      {query.isError && (
        <Button ghost size='small' onClick={() => void query.refetch()}>
          {t('monitor.queryError')} · {t('monitor.retry')}
        </Button>
      )}
      {summary && (
        <>
          <SourceHealthStatus health={summary.sourceHealth} />
          <dl className={s.metrics}>
            {source.metrics(summary, t, locale).map((metric) => (
              <div className={s.metric} key={metric.label}>
                <dt className={s.label}>{metric.label}</dt>
                <dd className={s.value}>
                  <Link navigation='router' href={source.recordsHref(summary)}>
                    {metric.value}
                  </Link>
                </dd>
              </div>
            ))}
          </dl>
          {source.notes?.(summary, t, locale).map((note) => (
            <p key={note} className={s.note}>
              {note}
            </p>
          ))}
          {summary.runtime.coverage && (
            <p className={s.note}>
              {t(
                summary.runtime.coverage.state === 'COMPLETE'
                  ? 'monitor.coverageComplete'
                  : summary.runtime.coverage.state === 'PARTIAL'
                    ? 'monitor.coveragePartial'
                    : 'monitor.coverageUnavailable',
              )}
            </p>
          )}
          <MetricReasons
            reasons={[
              ...(summary.runtime.coverage?.reasons ?? []),
              ...(summary.runtime.executionFailureRate?.reasons ?? []),
            ]}
          />
          <ul className={s.list}>
            {summary.recentFindings.map((finding) => (
              <li key={finding.findingId}>
                <Link
                  navigation='router'
                  href={`${source.href}${source.href.includes('?') ? '&' : '?'}findingId=${encodeURIComponent(finding.findingId)}`}
                  className={s.finding}
                >
                  <span className={s.findingTitle}>{findingTitle(finding, t)}</span>
                  <time className={s.note} dateTime={finding.lastSeenAt}>
                    {new Date(finding.lastSeenAt).toLocaleString(locale)} ›
                  </time>
                </Link>
              </li>
            ))}
          </ul>
          {summary.detectorRuns.length ? (
            <ul className={s.detectors}>
              {summary.detectorRuns.map((run) => (
                <DetectorRunStatus key={run.detector} run={run} now={now} />
              ))}
            </ul>
          ) : (
            <p className={s.note}>{t('monitor.detectionNotRun')}</p>
          )}
        </>
      )}
    </section>
  )
}
