import { GATE_ACTION } from '@groupher/contracts/gate'
import { useQuery } from '@tanstack/react-query'
import { useState } from 'react'

import { browserGraphQLRequest } from '~/graphql/client'
import useGate from '~/hooks/useGate'
import useTrans from '~/hooks/useTrans'
import { pagedCommunityFindings } from '~/schemas/pages/logger'
import useAccount from '~/stores/account/hooks'
import useCommunity from '~/stores/community/hooks'
import ObserverGroups from '~/unit/ObserverGroups'
import { categoryLabel, severityLabel } from '~/unit/ObserverGroups/finding'
import FindingImpact from '~/unit/ObserverGroups/FindingImpact'
import { localDay, localDayBoundary, observerPeriods } from '~/unit/ObserverGroups/periods'

import FindingDetail from './FindingDetail'
import useSalon from './salon'
import type { TFindingSort, TFindingsProps, TFindingsSearch } from './spec'

export default function Findings({ search, onSearch }: TFindingsProps) {
  const s = useSalon()
  const { t, locale } = useTrans()
  const [today] = useState(localDay)
  const day = search.findingDay ?? today
  const time = (value: string) => new Date(value).toLocaleString(locale)
  const { slug, ref } = useCommunity()
  const { accountScope } = useAccount()
  const gate = useGate({ community: { slug, ref: ref ?? '' } })
  const resource = { scope: 'community' as const, community: slug }
  const allowed = gate.can(GATE_ACTION.LOGGER_READ, resource)
  const canFilterUser = gate.can(GATE_ACTION.LOGGER_USER_READ, resource)
  const variables = {
    community: slug,
    filter: {
      component: search.findingComponent,
      includeInactive: search.findingHistory,
      sort: search.findingSort,
      periods: observerPeriods(day),
      from: search.findingFrom && localDayBoundary(search.findingFrom),
      until: search.findingUntil && localDayBoundary(search.findingUntil, 1),
    },
    cursor: search.findingCursor,
  }
  const list = useQuery({
    queryKey: ['community-findings', 'list', accountScope, variables],
    queryFn: () => {
      if (!accountScope) throw new Error('Account context required for findings')
      return browserGraphQLRequest(pagedCommunityFindings, variables, { accountScope })
    },
    enabled: !!accountScope && allowed && !search.findingId,
  })
  const page = list.data?.pagedCommunityFindings
  const update = (patch: Partial<TFindingsSearch>) =>
    onSearch({ findingCursor: undefined, findingDay: day, ...patch })

  if (gate.loading) return <p className={s.section}>{t('logger.loadingPermissions')}</p>
  if (gate.error) return <p className={s.section}>{t('logger.permissionError')}</p>
  if (!allowed) return <p className={s.section}>{t('logger.denied')}</p>
  if (search.findingId)
    return (
      <FindingDetail
        key={search.findingId}
        community={slug}
        id={search.findingId}
        canFilterUser={canFilterUser}
        search={search}
        onSearch={onSearch}
      />
    )

  return (
    <section className={s.section}>
      <h1 className={s.heading}>{t('logger.findings')}</h1>
      <div className={s.controls}>
        <label>
          {t('logger.component')}{' '}
          <select
            className={s.input}
            value={search.findingComponent ?? ''}
            onChange={(e) =>
              update({
                findingComponent:
                  (e.currentTarget.value as TFindingsSearch['findingComponent']) || undefined,
              })
            }
          >
            <option value=''>{t('logger.all')}</option>
            <option value='command'>{t('logger.command')}</option>
            <option value='ticket_projection'>{t('logger.ticketProjection')}</option>
          </select>
        </label>
        <label>
          {t('logger.findingSort')}{' '}
          <select
            className={s.input}
            value={search.findingSort ?? 'RECENT'}
            onChange={(e) => update({ findingSort: e.currentTarget.value as TFindingSort })}
          >
            <option value='RECENT'>{t('logger.findingRecent')}</option>
            <option value='OCCURRENCES'>{t('logger.findingOccurrences')}</option>
            <option value='RATIO'>{t('logger.findingRatio')}</option>
          </select>
        </label>
        <label>
          {t('observer.findingFrom')}{' '}
          <input
            type='date'
            className={s.input}
            value={search.findingFrom ?? ''}
            onChange={(event) => update({ findingFrom: event.currentTarget.value || undefined })}
          />
        </label>
        <label>
          {t('observer.findingUntil')}{' '}
          <input
            type='date'
            className={s.input}
            value={search.findingUntil ?? ''}
            onChange={(event) => update({ findingUntil: event.currentTarget.value || undefined })}
          />
        </label>
        <label>
          <input
            type='checkbox'
            checked={search.findingHistory ?? false}
            onChange={(e) => update({ findingHistory: e.currentTarget.checked || undefined })}
          />{' '}
          {t('logger.findingHistory')}
        </label>
      </div>
      {list.isError ? (
        <button type='button' onClick={() => void list.refetch()}>
          {t('logger.queryError')}
        </button>
      ) : list.isPending ? (
        <p className={s.muted}>{t('logger.findingLoading')}</p>
      ) : page?.entries.length ? (
        <ObserverGroups
          listClass={s.list}
          groups={page.groups}
          entries={page.entries}
          periodOf={(finding) => finding.period}
          render={(finding) => (
            <li key={finding.findingId}>
              <button
                type='button'
                className={s.row}
                onClick={() =>
                  onSearch({
                    findingId: finding.findingId,
                    findingDay: day,
                    evidenceCursor: undefined,
                  })
                }
              >
                <span>
                  <strong>{finding.title}</strong>
                  <span className='block text-sm text-neutral-500'>
                    {t(categoryLabel[finding.category])} · {t(severityLabel[finding.severity])}
                  </span>
                </span>
                <span className={s.muted}>
                  <FindingImpact impact={finding.impact} /> ·{' '}
                  <time dateTime={finding.firstSeenAt}>{time(finding.firstSeenAt)}</time>
                  {' – '}
                  <time dateTime={finding.lastSeenAt}>{time(finding.lastSeenAt)}</time>
                  {!finding.active && <> · {t('logger.findingInactive')}</>}
                </span>
              </button>
            </li>
          )}
        />
      ) : (
        <p className={s.muted}>{t('logger.findingEmpty')}</p>
      )}
      {(search.findingCursor || page?.hasNextPage) && (
        <div className={s.controls}>
          <button
            type='button'
            disabled={!search.findingCursor}
            onClick={() => update({ findingDay: today })}
          >
            {t('logger.first')}
          </button>
          <button
            type='button'
            disabled={!page?.hasNextPage}
            onClick={() => update({ findingCursor: page?.endCursor ?? undefined })}
          >
            {t('logger.next')}
          </button>
        </div>
      )}
    </section>
  )
}
