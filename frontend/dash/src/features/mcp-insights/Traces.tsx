import { useQuery } from '@tanstack/react-query'
import { Link } from '@tanstack/react-router'
import { type SubmitEvent, useState } from 'react'

import { browserGraphQLRequest } from '~/graphql/client'
import useTrans from '~/hooks/useTrans'
import useAccount from '~/stores/account/hooks'
import ObserverGroups from '~/unit/ObserverGroups'
import { localDay, observerPeriods, occurrencePeriod } from '~/unit/ObserverGroups/periods'

import { utcTime } from './format'
import { mcpTraces } from './queries'
import useSalon from './salon'
import {
  type ChangeSearch,
  type InsightSearch,
  traceFilter,
  validateInsightSearch,
  relativeWindow,
  windowFrom,
} from './search'
import TraceDetail from './TraceDetail'

const filters = [
  ['tool', 'tool'],
  ['requestId', 'request_id'],
  ['result', 'result'],
  ['failureStage', 'stage'],
  ['failureField', 'field'],
  ['errorCode', 'error_code'],
  ['login', 'login'],
  ['communitySlug', 'community'],
  ['client', 'client'],
  ['transport', 'transport'],
  ['intent', 'reported_intent'],
  ['mcpRelease', 'worker_release'],
  ['apiRelease', 'api_release'],
] as const

export default function Traces({
  search,
  changeSearch,
}: {
  search: InsightSearch
  changeSearch: ChangeSearch
}) {
  const s = useSalon()
  const { t, locale } = useTrans()
  const { accountScope } = useAccount()
  const [today] = useState(localDay)
  const day = search.traceDay ?? today
  const periods = observerPeriods(day)
  const filter = { ...traceFilter(search), periods }
  const query = useQuery({
    queryKey: ['platform-mcp-traces', accountScope, filter, search.traceCursor],
    queryFn: () =>
      browserGraphQLRequest(
        mcpTraces,
        { filter, first: 30, after: search.traceCursor },
        { accountScope: accountScope ?? undefined },
      ),
    enabled: !!accountScope && !search.callId,
  })
  const page = query.data?.pagedMcpCalls
  const selectedWindow = windowFrom(page ?? search)

  if (search.callId) return <TraceDetail callId={search.callId} search={search} />

  function submit(event: SubmitEvent<HTMLFormElement>) {
    event.preventDefault()
    const form = new FormData(event.currentTarget)
    const submitted = Object.fromEntries(form)
    const proposed = Number(form.get('interval'))
    const targetWindow = proposed > 0 ? relativeWindow(proposed) : selectedWindow
    const { callId, ...input } = validateInsightSearch({
      ...search,
      ...submitted,
      ...targetWindow,
      feedbackCursor: undefined,
      traceCursor: undefined,
      traceDay: today,
      missingFailureField:
        form.has('missingFailureField') && !String(submitted.failureField ?? '').trim(),
    })

    changeSearch({ ...input, callId, view: 'traces' })
  }

  return (
    <section className={s.section}>
      <form onSubmit={submit} key={JSON.stringify(search)}>
        <div className={s.controls}>
          <label className={s.label}>
            {t('mcp_insights.window')}
            <select className={s.input} name='interval' defaultValue=''>
              <option value=''>{t('mcp_insights.recent_window')}</option>
              <option value='1'>{t('mcp_insights.last_day')}</option>
              <option value='7'>{t('mcp_insights.last_week')}</option>
              <option value='30'>{t('mcp_insights.last_month')}</option>
            </select>
          </label>
          {filters.slice(0, 3).map(([name, label]) => (
            <label className={s.label} key={name}>
              {t(`mcp_insights.${label}`)}
              <input className={s.input} name={name} defaultValue={search[name]} maxLength={128} />
            </label>
          ))}
          <label className={s.label}>
            {t('mcp_insights.call_id')}
            <input className={s.input} name='callId' maxLength={36} />
          </label>
          <button type='submit' className={s.button}>
            {t('mcp_insights.apply')}
          </button>
          <Link to='/mcp-insights' search={{ view: 'traces' }} className={s.link}>
            {t('mcp_insights.clear')}
          </Link>
        </div>
        <details className='mt-3'>
          <summary className={s.text}>{t('mcp_insights.filters')}</summary>
          <div className={`mt-2 ${s.controls}`}>
            {filters.slice(3).map(([name, label]) => (
              <label className={s.label} key={name}>
                {t(`mcp_insights.${label}`)}
                <input
                  className={s.input}
                  name={name}
                  defaultValue={search[name]}
                  maxLength={128}
                />
              </label>
            ))}
            <label className='flex min-h-8 items-center gap-2 text-sm'>
              <input
                name='missingFailureField'
                type='checkbox'
                defaultChecked={search.missingFailureField}
              />
              {t('mcp_insights.missing_field')}
            </label>
          </div>
        </details>
      </form>
      {selectedWindow.windowStart && selectedWindow.windowEnd && (
        <p className={s.text}>
          {t('mcp_insights.window')} · {utcTime(selectedWindow.windowStart, locale)} –{' '}
          {utcTime(selectedWindow.windowEnd, locale)}
          {selectedWindow.visibleUntil && (
            <>
              {' '}
              · {t('mcp_insights.as_of')} {utcTime(selectedWindow.visibleUntil, locale)}
            </>
          )}
        </p>
      )}
      {query.isPending && <p className={s.text}>{t('mcp_insights.loading')}</p>}
      {page?.latestReceivedAt && (
        <p className={s.text}>
          {t('mcp_insights.last_received')} · {utcTime(page.latestReceivedAt, locale)} UTC
        </p>
      )}
      {query.isError && (
        <p role='alert' className={s.error}>
          {t('mcp_insights.load_error')}{' '}
          <button type='button' className={s.link} onClick={() => void query.refetch()}>
            {t('mcp_insights.retry')}
          </button>
        </p>
      )}
      {page && page.entries.length === 0 && (
        <p className={s.text}>
          {t(page.latestReceivedAt ? 'mcp_insights.empty_traces' : 'mcp_insights.not_collected')}
        </p>
      )}
      {page && page.entries.length > 0 && (
        <ObserverGroups
          listClass={s.list}
          entries={page.entries}
          groups={page.groups}
          periodOf={(entry) => occurrencePeriod(entry.occurredAt, periods)}
          render={(entry) => (
            <li key={entry.callId}>
              <Link
                to='/mcp-insights'
                search={{ ...search, ...selectedWindow, traceDay: day, callId: entry.callId }}
                className={s.listItem}
              >
                <span>
                  <strong>{entry.tool}</strong>
                  <span className={`mt-1 block ${s.text}`}>
                    {entry.result}
                    {entry.failureStage && ` · ${entry.failureStage}`}
                    {entry.errorCode && ` · ${entry.errorCode}`}
                  </span>
                </span>
                <span className={s.text}>
                  <time dateTime={entry.occurredAt}>{utcTime(entry.occurredAt, locale)}</time> ·{' '}
                  {entry.durationMs} ms
                </span>
              </Link>
            </li>
          )}
        />
      )}
      {(search.traceCursor || page?.hasNextPage) && (
        <div className='flex justify-end gap-3'>
          <button
            type='button'
            className={s.button}
            disabled={!search.traceCursor}
            onClick={() =>
              changeSearch({ ...selectedWindow, traceDay: today, traceCursor: undefined })
            }
          >
            {t('mcp_insights.first')}
          </button>
          <button
            type='button'
            className={s.button}
            disabled={!page?.hasNextPage || !page.endCursor}
            onClick={() =>
              changeSearch({
                ...selectedWindow,
                traceDay: day,
                traceCursor: page?.endCursor ?? undefined,
              })
            }
          >
            {t('mcp_insights.next')}
          </button>
        </div>
      )}
    </section>
  )
}
