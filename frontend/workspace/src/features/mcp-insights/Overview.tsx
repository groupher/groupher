import { useQuery } from '@tanstack/react-query'
import { Link } from '@tanstack/react-router'
import type { SubmitEvent } from 'react'

import { browserGraphQLRequest } from '~/graphql/client'
import useTrans from '~/hooks/useTrans'
import useAccount from '~/stores/account/hooks'

import { ratio, utcTime } from './format'
import { mcpInsightsOverview } from './queries'
import useSalon from './salon'
import {
  type ChangeSearch,
  type InsightSearch,
  traceFilter,
  validateInsightSearch,
  relativeWindow,
  windowFrom,
} from './search'

export default function Overview({
  search,
  changeSearch,
}: {
  search: InsightSearch
  changeSearch: ChangeSearch
}) {
  const s = useSalon()
  const { t, locale } = useTrans()
  const { accountScope } = useAccount()
  const filter = {
    ...windowFrom(search),
    windowDays: search.windowEnd ? undefined : search.windowDays,
    tool: search.tool,
    client: search.client,
    mcpRelease: search.mcpRelease,
  }
  const query = useQuery({
    queryKey: ['platform-mcp-overview', accountScope, filter],
    queryFn: () =>
      browserGraphQLRequest(
        mcpInsightsOverview,
        { filter },
        { accountScope: accountScope ?? undefined },
      ),
    enabled: !!accountScope,
  })
  const page = query.data?.mcpInsightsOverview
  const window = windowFrom(page ?? search)
  const known = page ? page.total - page.unknown : 0
  const toTraces = (extra: Partial<InsightSearch> = {}): InsightSearch => ({
    ...search,
    ...traceFilter({}),
    ...filter,
    ...window,
    windowDays: undefined,
    feedbackCursor: undefined,
    ...extra,
    view: 'traces',
    callId: undefined,
    traceCursor: undefined,
  })

  function submit(event: SubmitEvent<HTMLFormElement>) {
    event.preventDefault()
    const form = new FormData(event.currentTarget)
    const days = Number(form.get('interval'))
    const time = days > 0 ? relativeWindow(days) : window
    changeSearch(
      validateInsightSearch({
        ...search,
        ...Object.fromEntries(form),
        ...time,
        feedbackCursor: undefined,
        traceCursor: undefined,
      }),
    )
  }

  return (
    <section className={s.section}>
      <form className={s.controls} key={JSON.stringify(filter)} onSubmit={submit}>
        <label className={s.label}>
          {t('mcp_insights.window')}
          <select className={s.input} name='interval' defaultValue=''>
            <option value=''>{t('mcp_insights.recent_window')}</option>
            <option value='1'>{t('mcp_insights.last_day')}</option>
            <option value='7'>{t('mcp_insights.last_week')}</option>
            <option value='30'>{t('mcp_insights.last_month')}</option>
          </select>
        </label>
        {(['tool', 'client', 'mcpRelease'] as const).map((key) => (
          <label className={s.label} key={key}>
            {t(key === 'mcpRelease' ? 'mcp_insights.worker_release' : `mcp_insights.${key}`)}
            <input className={s.input} name={key} defaultValue={search[key]} maxLength={128} />
          </label>
        ))}
        <button type='submit' className={s.button}>
          {t('mcp_insights.apply')}
        </button>
        <Link to='/mcp-insights' search={{ view: 'overview' }} className={s.link}>
          {t('mcp_insights.clear')}
        </Link>
      </form>
      {query.isPending && <p className={s.text}>{t('mcp_insights.loading')}</p>}
      {query.isError && (
        <p role='alert' className={s.error}>
          {t('mcp_insights.load_error')}{' '}
          <button type='button' className={s.link} onClick={() => void query.refetch()}>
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
          <p className={s.text}>
            {t('mcp_insights.last_received')} ·{' '}
            {page.latestReceivedAt
              ? utcTime(page.latestReceivedAt, locale)
              : t('mcp_insights.unknown')}
            {' · '}
            {t('mcp_insights.last_analyzed')} ·{' '}
            {page.latestAnalyzedAt
              ? utcTime(page.latestAnalyzedAt, locale)
              : t('mcp_insights.unknown')}
          </p>
          <dl className={s.facts}>
            <div>
              <dt className={s.labelMuted}>{t('mcp_insights.total_calls')}</dt>
              <dd>
                <Link className={s.link} to='/mcp-insights' search={toTraces()}>
                  {page.total}
                </Link>
              </dd>
            </div>
            {(
              [
                ['success', 'succeeded', page.succeeded],
                ['rejected', 'rejected', page.rejected],
                ['failed', 'failed', page.failed],
                ['unavailable', 'unavailable', page.unavailable],
                ['unknown', 'unknown_results', page.unknown],
              ] as const
            ).map(([result, label, count]) => (
              <div key={result}>
                <dt className={s.labelMuted}>{t(`mcp_insights.${label}`)}</dt>
                <dd>
                  {count > 0 ? (
                    <Link className={s.link} to='/mcp-insights' search={toTraces({ result })}>
                      {count}
                    </Link>
                  ) : (
                    count
                  )}
                  {known > 0 &&
                    (result === 'success' || result === 'rejected') &&
                    ` · ${t(result === 'success' ? 'mcp_insights.success_rate' : 'mcp_insights.rejection_rate')} ${ratio((count * 1_000_000) / known, locale)}`}
                </dd>
              </div>
            ))}
            <div>
              <dt className={s.labelMuted}>{t('mcp_insights.p95')}</dt>
              <dd>
                {page.p95DurationMs == null
                  ? t('mcp_insights.unknown')
                  : `${page.p95DurationMs} ms`}
              </dd>
            </div>
            <div>
              <dt className={s.labelMuted}>{t('mcp_insights.unique_users')}</dt>
              <dd>{page.distinctUsers}</dd>
            </div>
            <div>
              <dt className={s.labelMuted}>{t('mcp_insights.unique_communities')}</dt>
              <dd>{page.distinctCommunities}</dd>
            </div>
          </dl>
          {page.total === 0 && (
            <p className={s.text}>
              {t(
                page.latestReceivedAt ? 'mcp_insights.empty_traces' : 'mcp_insights.not_collected',
              )}
            </p>
          )}
          <p className={s.text}>{t('mcp_insights.unknown_collection_gaps')}</p>
          {!!page.tools.length && (
            <ul className={s.list}>
              {page.tools.map((bucket) => (
                <li key={bucket.tool}>
                  <Link
                    className={s.listItem}
                    to='/mcp-insights'
                    search={toTraces({ tool: bucket.tool })}
                  >
                    <strong>{bucket.tool}</strong>
                    <span className={s.text}>
                      {bucket.total} · {t('mcp_insights.p95')}{' '}
                      {bucket.p95DurationMs == null
                        ? t('mcp_insights.unknown')
                        : `${bucket.p95DurationMs} ms`}
                    </span>
                  </Link>
                </li>
              ))}
            </ul>
          )}
        </>
      )}
    </section>
  )
}
