import { skipToken, useQuery } from '@tanstack/react-query'
import { useEffect, useRef } from 'react'

import { browserGraphQLRequest } from '~/graphql/client'
import useTrans from '~/hooks/useTrans'
import useAccount from '~/stores/account/hooks'
import Button from '~/ui/Buttons/Button'
import { validDay } from '~/unit/MonitorGroups/periods'

import { apiDayWindow } from './api-time'
import ApiRecordFilters from './ApiRecordFilters'
import ApiRecordPanel from './ApiRecordPanel'
import ApiRecordRow from './ApiRecordRow'
import ApiStatsSummary from './ApiStatsSummary'
import ApiToolbar from './ApiToolbar'
import {
  communityApiEvents,
  communityApiStats,
  platformApiEvents,
  platformApiStats,
} from './queries'
import useSalon from './salon/api'
import type { ObservationSearch } from './search'
import { staleMonitorCursor } from './stale-cursor'
import useMonitorClock from './useMonitorClock'

export default function ApiObservations({
  community,
  embedded = false,
  search = {},
  onSearch,
}: {
  embedded?: boolean
  community?: string
  search?: ObservationSearch
  onSearch: (search: ObservationSearch, replace?: boolean) => void
}) {
  const s = useSalon({ embedded })
  const { t, locale } = useTrans()
  const { accountScope } = useAccount()
  const clock = useMonitorClock()
  const previousDay = useRef(clock.day)
  const rollover = !search.day && previousDay.current !== clock.day
  const cursor = rollover ? undefined : search.cursor
  const day = search.day ?? clock.day
  useEffect(() => {
    if (!search.day && previousDay.current !== clock.day)
      onSearch({
        ...search,
        cursor: undefined,
        anchor: undefined,
        recordId: undefined,
        detailRecordType: undefined,
        recordTrail: undefined,
        recordTab: undefined,
        recordScroll: undefined,
        recordFocusId: undefined,
        findingId: undefined,
        evidenceCursor: undefined,
        evidenceScroll: undefined,
        returnRecordId: undefined,
      })
    previousDay.current = clock.day
  }, [clock.day, onSearch, search])
  const recordType = search.recordType ?? 'REQUESTS'
  const window = apiDayWindow(day)
  const filter = {
    recordType,
    after: window.after,
    before: window.before,
    requestId: search.requestId,
    login: search.login,
    status: recordType === 'REQUESTS' ? search.status : undefined,
    executionStatus: recordType === 'REQUESTS' ? search.executionStatus : undefined,
    minDurationMs: recordType === 'REQUESTS' ? search.minDurationMs : undefined,
    operationType: recordType === 'REQUESTS' ? search.operationType : undefined,
    stage: recordType === 'DECISIONS' ? search.stage : undefined,
    action: recordType === 'DECISIONS' ? search.action : undefined,
    result: recordType === 'DECISIONS' ? search.result : undefined,
    reason: recordType === 'DECISIONS' ? search.reason : undefined,
  }
  const context = { accountScope: accountScope ?? undefined }
  const query = useQuery({
    queryKey: ['monitor', community, accountScope, 'api', 'records', filter, cursor],
    queryFn: accountScope
      ? async () =>
          community
            ? (
                await browserGraphQLRequest(
                  communityApiEvents,
                  { community, filter, cursor },
                  context,
                )
              ).pagedCommunityApiEvents
            : (await browserGraphQLRequest(platformApiEvents, { filter, cursor }, context))
                .pagedPlatformApiEvents
      : skipToken,
  })
  const stats = useQuery({
    queryKey: ['monitor', community, accountScope, 'api', 'stats', filter, window.buckets],
    queryFn: accountScope
      ? async () =>
          community
            ? (
                await browserGraphQLRequest(
                  communityApiStats,
                  { community, filter, buckets: window.buckets },
                  context,
                )
              ).communityApiStats
            : (
                await browserGraphQLRequest(
                  platformApiStats,
                  { filter, buckets: window.buckets },
                  context,
                )
              ).platformApiStats
      : skipToken,
  })
  return (
    <section className={s.wrapper}>
      <ApiToolbar
        key={`${day}:${recordType}:${search.requestId ?? ''}`}
        day={day}
        recordType={recordType}
        requestId={search.requestId}
        onApply={(nextDay, nextType, requestId) => {
          const validated = validDay(nextDay)
          if (validated)
            onSearch({
              ...search,
              day: validated,
              recordType: nextType,
              requestId,
              cursor: undefined,
              recordId: undefined,
              detailRecordType: undefined,
              recordTrail: undefined,
              ...(nextType !== recordType
                ? {
                    status: undefined,
                    executionStatus: undefined,
                    minDurationMs: undefined,
                    operationType: undefined,
                    stage: undefined,
                    action: undefined,
                    result: undefined,
                    reason: undefined,
                  }
                : {}),
            })
        }}
      />
      <ApiRecordFilters key={JSON.stringify(filter)} search={search} onSearch={onSearch} />
      {stats.data && <ApiStatsSummary stats={stats.data} />}
      {stats.isError && (
        <Button ghost size='small' onClick={() => void stats.refetch()}>
          {t('monitor.queryError')} · {t('monitor.summary')} · {t('monitor.retry')}
        </Button>
      )}
      <p className={s.note}>
        {t('monitor.timezone')} · {Intl.DateTimeFormat().resolvedOptions().timeZone}
        {query.data ? ` · ${Intl.NumberFormat(locale).format(query.data.total)}` : ''}
      </p>
      {query.isPending && <p>{t('logger.loading')}</p>}
      {query.isError && (
        <Button
          ghost
          onClick={() => {
            if (staleMonitorCursor(query.error)) onSearch({ ...search, cursor: undefined })
            else void query.refetch()
          }}
        >
          {t(
            staleMonitorCursor(query.error) ? 'monitor.listSnapshotChanged' : 'monitor.queryError',
          )}{' '}
          · {t('monitor.retry')}
        </Button>
      )}
      {query.data && (
        <>
          <ul className={s.list}>
            {query.data.entries.map((record) => (
              <ApiRecordRow
                key={`${record.recordType}:${record.recordId}`}
                record={record}
                onOpen={() =>
                  onSearch({
                    ...search,
                    day,
                    recordId: record.recordId,
                    recordType: record.recordType,
                    recordTrail: undefined,
                    recordTab: 'overview',
                  })
                }
              />
            ))}
          </ul>
          {!query.data.entries.length && <p className={s.empty}>{t('monitor.emptyRecords')}</p>}
          {(search.cursor || query.data.hasNextPage) && (
            <div className={s.pagination}>
              <Button
                ghost
                size='small'
                disabled={!search.cursor}
                onClick={() => onSearch({ ...search, cursor: undefined })}
              >
                {t('logger.first')}
              </Button>
              {query.data.hasNextPage && (
                <Button
                  ghost
                  size='small'
                  onClick={() =>
                    onSearch({ ...search, cursor: query.data?.endCursor ?? undefined })
                  }
                >
                  {t('logger.next')}
                </Button>
              )}
            </div>
          )}
        </>
      )}
      {search.recordId && (
        <ApiRecordPanel community={community} search={search} onSearch={onSearch} />
      )}
    </section>
  )
}
