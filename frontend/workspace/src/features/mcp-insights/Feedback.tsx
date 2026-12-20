import { useQuery } from '@tanstack/react-query'
import { Link } from '@tanstack/react-router'
import type { SubmitEvent } from 'react'

import { browserGraphQLRequest } from '~/graphql/client'
import useTrans from '~/hooks/useTrans'
import useAccount from '~/stores/account/hooks'

import catalog from '../../../../../packages/contracts/mcp-tools.contract.json'
import { utcTime } from './format'
import { mcpFeedback } from './queries'
import useSalon from './salon'
import {
  type ChangeSearch,
  type InsightSearch,
  traceFilter,
  validateInsightSearch,
  windowFrom,
} from './search'

export default function Feedback({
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
  }
  const variables = {
    filter,
    category: search.feedbackCategory,
    first: 30,
    after: search.feedbackCursor,
  }
  const query = useQuery({
    queryKey: ['platform-mcp-feedback', accountScope, variables],
    queryFn: () =>
      browserGraphQLRequest(mcpFeedback, variables, { accountScope: accountScope ?? undefined }),
    enabled: !!accountScope,
  })
  const page = query.data?.pagedMcpFeedback
  const window = windowFrom(page ?? search)

  function submit(event: SubmitEvent<HTMLFormElement>) {
    event.preventDefault()
    const updated = validateInsightSearch({
      ...search,
      ...window,
      ...Object.fromEntries(new FormData(event.currentTarget)),
    })
    changeSearch({ ...updated, feedbackCursor: undefined, traceCursor: undefined })
  }

  return (
    <section className={s.section}>
      <form className={s.controls} onSubmit={submit} key={JSON.stringify(variables)}>
        <label className={s.label}>
          {t('mcp_insights.tool')}
          <input name='tool' className={s.input} maxLength={128} defaultValue={search.tool} />
        </label>
        <label className={s.label}>
          {t('mcp_insights.category')}
          <select
            name='feedbackCategory'
            className={s.input}
            defaultValue={search.feedbackCategory ?? ''}
          >
            <option value=''>{t('mcp_insights.all_categories')}</option>
            {catalog.feedback.categories.map((category) => (
              <option key={category} value={category}>
                {category === 'missing_capability'
                  ? t('mcp_insights.missing_capability')
                  : category}
              </option>
            ))}
          </select>
        </label>
        <button type='submit' className={s.button}>
          {t('mcp_insights.apply')}
        </button>
        <Link to='/mcp-insights' search={{ view: 'feedback' }} className={s.link}>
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
      {page?.entries.length === 0 && <p className={s.text}>{t('mcp_insights.empty_feedback')}</p>}
      {page && (
        <p className={s.text}>
          {t('mcp_insights.feedback_rate')} ·{' '}
          {page.eligibleCalls > 0
            ? `${new Intl.NumberFormat(locale, { style: 'percent', maximumFractionDigits: 2 }).format(page.feedbackCalls / page.eligibleCalls)} (${page.feedbackCalls} / ${page.eligibleCalls})`
            : t('mcp_insights.no_eligible_feedback')}
          {' · '}
          {t('mcp_insights.feedback_rate_window')}
        </p>
      )}
      {page && (
        <p className={s.text}>
          {t('mcp_insights.window')} · {utcTime(page.windowStart, locale)} –{' '}
          {utcTime(page.windowEnd, locale)}
          {' · '}
          {t('mcp_insights.as_of')} {utcTime(page.visibleUntil, locale)}
        </p>
      )}
      {!!page?.entries.length && (
        <ul className={s.list}>
          {page.entries.map((entry) => (
            <li key={entry.callId + ':' + entry.category}>
              <Link
                to='/mcp-insights'
                className={s.listItem}
                search={{
                  ...search,
                  ...traceFilter({}),
                  view: 'traces',
                  callId: entry.callId,
                  traceCursor: undefined,
                  feedbackCursor: undefined,
                  windowStart: undefined,
                  windowEnd: undefined,
                  visibleUntil: page.visibleUntil,
                  result: undefined,
                  tool: entry.tool,
                }}
              >
                <span>
                  <strong>{entry.tool}</strong>
                  <span className={`mt-1 block ${s.text}`}>
                    {entry.category === 'missing_capability'
                      ? t('mcp_insights.missing_capability')
                      : entry.category}
                  </span>
                </span>
                <time dateTime={entry.occurredAt} className={s.text}>
                  {utcTime(entry.occurredAt, locale)}
                </time>
              </Link>
            </li>
          ))}
        </ul>
      )}
      {(search.feedbackCursor || page?.hasNextPage) && (
        <div className='flex justify-end gap-3'>
          <button
            type='button'
            className={s.button}
            disabled={!search.feedbackCursor}
            onClick={() => changeSearch({ ...window, feedbackCursor: undefined })}
          >
            {t('mcp_insights.first')}
          </button>
          <button
            type='button'
            className={s.button}
            disabled={!page?.hasNextPage || !page.endCursor}
            onClick={() =>
              changeSearch({ ...window, feedbackCursor: page?.endCursor ?? undefined })
            }
          >
            {t('mcp_insights.next')}
          </button>
        </div>
      )}
    </section>
  )
}
