import { useQuery } from '@tanstack/react-query'
import { Link } from '@tanstack/react-router'
import type { SubmitEvent } from 'react'

import { browserGraphQLRequest } from '~/graphql/client'
import useTrans from '~/hooks/useTrans'
import useAccount from '~/stores/account/hooks'

import { ratio, utcTime } from './format'
import { mcpFindingComparison } from './queries'
import useSalon from './salon'
import {
  type ChangeSearch,
  type FindingWindow,
  type InsightSearch,
  traceFromFinding,
  validateInsightSearch,
  windowFrom,
} from './search'

export default function FindingComparison({
  findingId,
  finding,
  search,
  changeSearch,
}: {
  findingId: string
  finding: FindingWindow
  search: InsightSearch
  changeSearch: ChangeSearch
}) {
  const s = useSalon()
  const { t, locale } = useTrans()
  const { accountScope } = useAccount()
  const { baselineRelease = '', currentRelease = '' } = search
  const comparison = useQuery({
    queryKey: [
      'platform-mcp-finding-comparison',
      accountScope,
      findingId,
      baselineRelease,
      currentRelease,
    ],
    queryFn: () =>
      browserGraphQLRequest(
        mcpFindingComparison,
        { findingId, baselineRelease, currentRelease },
        { accountScope: accountScope ?? undefined },
      ),
    enabled:
      !!accountScope && !!baselineRelease && !!currentRelease && baselineRelease !== currentRelease,
  })
  const page = comparison.data?.mcpFindingVersionComparison

  function submit(event: SubmitEvent<HTMLFormElement>) {
    event.preventDefault()
    const { baselineRelease, currentRelease } = validateInsightSearch(
      Object.fromEntries(new FormData(event.currentTarget)),
    )
    changeSearch({ baselineRelease, currentRelease })
  }

  return (
    <section className='space-y-3'>
      <h3 className={s.title}>{t('mcp_insights.versions')}</h3>
      <form className={s.controls} onSubmit={submit} key={baselineRelease + ':' + currentRelease}>
        <label className={s.label}>
          {t('mcp_insights.baseline_release')}
          <input
            name='baselineRelease'
            className={s.input}
            defaultValue={baselineRelease}
            maxLength={100}
            required
          />
        </label>
        <label className={s.label}>
          {t('mcp_insights.current_release')}
          <input
            name='currentRelease'
            className={s.input}
            defaultValue={currentRelease}
            maxLength={100}
            required
          />
        </label>
        <button type='submit' className={s.button}>
          {t('mcp_insights.compare')}
        </button>
      </form>
      {baselineRelease && baselineRelease === currentRelease && (
        <p role='alert' className={s.error}>
          {t('mcp_insights.distinct_releases')}
        </p>
      )}
      {comparison.isFetching && (
        <p role='status' className={s.text}>
          {t('mcp_insights.loading')}
        </p>
      )}
      {comparison.isError && (
        <p role='alert' className={s.error}>
          {t('mcp_insights.load_error')}{' '}
          <button type='button' className={s.link} onClick={() => void comparison.refetch()}>
            {t('mcp_insights.retry')}
          </button>
        </p>
      )}
      {page && (
        <>
          <p className={s.text}>
            {t('mcp_insights.window')} · {utcTime(page.windowStart, locale)} –{' '}
            {utcTime(page.windowEnd, locale)}
            {' · '}
            {t('mcp_insights.as_of')} {utcTime(page.visibleUntil, locale)}
          </p>
          <dl className={s.facts}>
            {(
              [
                ['baseline_release', page.baseline],
                ['current_release', page.current],
              ] as const
            ).map(([label, item]) => (
              <div key={label}>
                <dt className={s.labelMuted}>{t(`mcp_insights.${label}`)}</dt>
                <dd>
                  <strong>{item.release}</strong>
                  <p className={s.text}>
                    {item.samples > 0
                      ? `${t('mcp_insights.sample_size')} ${item.samples} · ${t('mcp_insights.occurrences')} ${item.occurrences} · ${item.ratioPpm == null ? t('mcp_insights.unknown') : ratio(item.ratioPpm, locale)}`
                      : t('mcp_insights.no_samples')}
                  </p>
                  <p className={s.text}>
                    {item.evidenceStatus === 'expired'
                      ? t('mcp_insights.samples_expired')
                      : item.evidenceStatus === 'insufficient'
                        ? t('mcp_insights.insufficient_samples')
                        : item.thresholdMet == null
                          ? t('mcp_insights.unknown')
                          : t(
                              item.thresholdMet
                                ? 'mcp_insights.threshold_met'
                                : 'mcp_insights.threshold_not_met',
                            )}
                  </p>
                  {item.occurrences > 0 && (
                    <Link
                      to='/mcp-insights'
                      className={s.link}
                      search={{
                        ...search,
                        ...traceFromFinding(finding, {}),
                        ...windowFrom(page),
                        mcpRelease: item.release,
                      }}
                    >
                      {t('mcp_insights.open_traces')}
                    </Link>
                  )}
                </dd>
              </div>
            ))}
          </dl>
        </>
      )}
    </section>
  )
}
