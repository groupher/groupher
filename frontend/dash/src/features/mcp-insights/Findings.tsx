import { useQuery } from '@tanstack/react-query'
import { Link } from '@tanstack/react-router'
import { type SubmitEvent, useState } from 'react'

import { browserGraphQLRequest } from '~/graphql/client'
import useTrans from '~/hooks/useTrans'
import useAccount from '~/stores/account/hooks'
import MonitorGroups from '~/unit/MonitorGroups'
import { categoryLabel, severityLabel } from '~/unit/MonitorGroups/finding'
import FindingImpact from '~/unit/MonitorGroups/FindingImpact'
import { localDay, localDayBoundary, monitorPeriods } from '~/unit/MonitorGroups/periods'

import { findingTitle } from '../monitor/finding-title'
import { staleMonitorCursor } from '../monitor/stale-cursor'
import FindingDetail from './FindingDetail'
import { metric, ratio, utcTime } from './format'
import { mcpFindings } from './queries'
import useSalon from './salon'
import {
  type ChangeSearch,
  findingCategories,
  findingStatuses,
  type InsightSearch,
  validateInsightSearch,
} from './search'

export default function Findings({
  search,
  changeSearch,
  canManage,
}: {
  search: InsightSearch
  changeSearch: ChangeSearch
  canManage: boolean
}) {
  const s = useSalon()
  const { t, locale } = useTrans()
  const { accountScope } = useAccount()
  const [today] = useState(localDay)
  const day = search.findingDay ?? today
  const selectedStatus = search.findingStatus ?? 'OPEN'
  const variables = {
    component: search.findingTool,
    detector: search.findingDetector,
    sort: search.findingSort ?? 'RECENT',
    status: selectedStatus === 'ALL' ? undefined : selectedStatus,
    includeInactive: search.history ?? selectedStatus !== 'OPEN',
    after: search.findingCursor,
    first: 30,
    periods: monitorPeriods(day),
    from: search.findingFrom && localDayBoundary(search.findingFrom),
    until: search.findingUntil && localDayBoundary(search.findingUntil, 1),
  } as const

  const query = useQuery({
    queryKey: ['platform-mcp-findings', accountScope, variables],
    queryFn: () =>
      browserGraphQLRequest(mcpFindings, variables, { accountScope: accountScope ?? undefined }),
    enabled: !!accountScope && !search.findingId,
  })
  const page = query.data?.pagedMcpFindings

  if (search.findingId)
    return (
      <FindingDetail
        findingId={search.findingId}
        search={search}
        changeSearch={changeSearch}
        canManage={canManage}
      />
    )

  function submit(event: SubmitEvent<HTMLFormElement>) {
    event.preventDefault()
    const form = new FormData(event.currentTarget)
    const entries = Object.fromEntries(form)
    const validated = validateInsightSearch({ ...entries, history: form.has('history') })
    changeSearch({
      findingTool: validated.findingTool,
      findingDetector: validated.findingDetector,
      findingSort: validated.findingSort,
      findingStatus: validated.findingStatus,
      history: validated.history,
      findingCursor: undefined,
      findingDay: day,
      findingFrom: validated.findingFrom,
      findingUntil: validated.findingUntil,
    })
  }

  return (
    <section className={s.section}>
      <form
        onSubmit={submit}
        className={s.controls}
        key={[
          search.findingTool,
          search.findingDetector,
          search.findingSort,
          selectedStatus,
          search.history,
        ].join(':')}
      >
        <label className={s.label}>
          {t('mcp_insights.status')}
          <select name='findingStatus' className={s.input} defaultValue={selectedStatus}>
            {findingStatuses.map((status) => (
              <option value={status} key={status}>
                {t(`mcp_insights.status_${status}`)}
              </option>
            ))}
            <option value='ALL'>{t('mcp_insights.all_statuses')}</option>
          </select>
        </label>
        <label className={s.label}>
          {t('mcp_insights.tool')}
          <input
            maxLength={128}
            className={s.input}
            name='findingTool'
            defaultValue={search.findingTool}
          />
        </label>
        <label className={s.label}>
          {t('mcp_insights.category')}
          <select name='findingDetector' className={s.input} defaultValue={search.findingDetector}>
            <option value=''>{t('mcp_insights.all_categories')}</option>
            {findingCategories.map((category) => (
              <option key={category} value={category}>
                {t(`mcp_insights.${category}`)}
              </option>
            ))}
          </select>
        </label>
        <label className={s.label}>
          {t('mcp_insights.sort')}
          <select name='findingSort' className={s.input} defaultValue={variables.sort}>
            <option value='OCCURRENCES'>{t('mcp_insights.occurrences')}</option>
            <option value='RATIO'>{t('mcp_insights.ratio')}</option>
            <option value='RECENT'>{t('mcp_insights.recent')}</option>
          </select>
        </label>
        <label className={s.label}>
          {t('monitor.findingFrom')}
          <input
            type='date'
            name='findingFrom'
            className={s.input}
            defaultValue={search.findingFrom}
          />
        </label>
        <label className={s.label}>
          {t('monitor.findingUntil')}
          <input
            type='date'
            name='findingUntil'
            className={s.input}
            defaultValue={search.findingUntil}
          />
        </label>
        <label className='flex min-h-8 items-center gap-2 text-sm'>
          <input name='history' type='checkbox' defaultChecked={search.history} />
          {t('mcp_insights.include_inactive')}
        </label>
        <button type='submit' className={s.button}>
          {t('mcp_insights.apply')}
        </button>
      </form>
      {page?.latestAnalyzedAt && (
        <p className={s.text}>
          {t('mcp_insights.last_analyzed')} · {utcTime(page.latestAnalyzedAt, locale)} UTC
        </p>
      )}
      {query.isPending && <p className={s.text}>{t('mcp_insights.loading')}</p>}
      {query.isError && (
        <p role='alert' className={s.error}>
          {t(
            staleMonitorCursor(query.error)
              ? 'monitor.listSnapshotChanged'
              : 'mcp_insights.load_error',
          )}{' '}
          <button
            type='button'
            className={s.link}
            onClick={() => {
              if (staleMonitorCursor(query.error)) changeSearch({ findingCursor: undefined })
              else void query.refetch()
            }}
          >
            {t('mcp_insights.retry')}
          </button>
        </p>
      )}
      {page?.entries.length === 0 && (
        <p className={s.text}>
          {t(page.latestAnalyzedAt ? 'mcp_insights.empty_findings' : 'mcp_insights.not_analyzed')}
        </p>
      )}
      {page && page.entries.length > 0 && (
        <MonitorGroups
          listClass={s.list}
          entries={page.entries}
          groups={page.groups}
          periodOf={(entry) => entry.period}
          render={(entry) => {
            const users = metric(entry.metrics, 'affected_users')
            return (
              <li key={entry.findingId}>
                <Link
                  to='/mcp-insights'
                  search={{
                    ...search,
                    findingId: entry.findingId,
                    findingDay: day,
                    evidenceCursor: undefined,
                    evidenceLogin: undefined,
                    evidenceCommunity: undefined,
                    evidenceRequestId: undefined,
                    historyEvidence: undefined,
                    reviewEvidence: undefined,
                  }}
                  className={s.listItem}
                >
                  <span>
                    <strong>{findingTitle(entry, t)}</strong>
                    <span className={`mt-1 block ${s.text}`}>
                      {entry.component}
                      {entry.category && ` · ${t(categoryLabel[entry.category])}`}
                      {entry.severity && ` · ${t(severityLabel[entry.severity])}`}
                      {` · ${t(`mcp_insights.status_${entry.status}`)}`}
                      {entry.status !== 'OPEN' &&
                        entry.recurrenceAt &&
                        ` · ${t('mcp_insights.recurrence_at')}`}
                      {!entry.active && ` · ${t('mcp_insights.inactive')}`}
                    </span>
                  </span>
                  <span className={s.text}>
                    {entry.impact ? <FindingImpact impact={entry.impact} /> : entry.occurrences} ·{' '}
                    {ratio(entry.ratioPpm, locale)}
                    {users != null && ` · ${t('mcp_insights.affected_users')} ${users}`}
                    {' · '}
                    <time dateTime={entry.firstSeenAt}>{utcTime(entry.firstSeenAt, locale)}</time>
                    {' – '}
                    <time dateTime={entry.lastSeenAt}>{utcTime(entry.lastSeenAt, locale)}</time>
                  </span>
                </Link>
              </li>
            )
          }}
        />
      )}
      {(search.findingCursor || page?.hasNextPage) && (
        <div className='flex justify-end gap-3'>
          <button
            type='button'
            className={s.button}
            disabled={!search.findingCursor}
            onClick={() => changeSearch({ findingCursor: undefined, findingDay: today })}
          >
            {t('mcp_insights.first')}
          </button>
          <button
            type='button'
            className={s.button}
            disabled={!page?.hasNextPage || !page.endCursor}
            onClick={() =>
              changeSearch({ findingCursor: page?.endCursor ?? undefined, findingDay: day })
            }
          >
            {t('mcp_insights.next')}
          </button>
        </div>
      )}
    </section>
  )
}
