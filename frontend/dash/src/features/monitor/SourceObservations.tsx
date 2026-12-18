import { skipToken, useQuery } from '@tanstack/react-query'
import { useEffect, useState } from 'react'

import useTrans from '~/hooks/useTrans'
import useAccount from '~/stores/account/hooks'
import Button from '~/ui/Buttons/Button'
import MonitorGroups from '~/unit/MonitorGroups'
import { localDay, monitorPeriods, occurrencePeriod } from '~/unit/MonitorGroups/periods'

import FindingBrowser from './FindingBrowser'
import ObservationPanel from './ObservationPanel'
import useSalon from './salon'
import type { ObservationSearch } from './search'
import type { ObservationRecord, ObservationSource } from './sources'
import SourceToolbar from './SourceToolbar'
import useMonitorClock from './useMonitorClock'

export default function SourceObservations({
  source,
  search = {},
  onSearch,
}: {
  source: ObservationSource
  search?: ObservationSearch
  onSearch: (value: ObservationSearch, replace?: boolean) => void
}) {
  const s = useSalon()
  const { t, locale } = useTrans()
  const { accountScope } = useAccount()
  const [initialAnchor] = useState(() => new Date().toISOString())
  const anchor = search.anchor ?? initialAnchor
  const periods = monitorPeriods(localDay(new Date(anchor)))
  const { view = 'findings', cursor, findingId, recordId, requestId } = search
  const window = {
    anchor,
    periods,
    requestId,
    day: search.day,
    level: search.level,
    component: search.component,
    tool: search.tool,
    result: search.result,
    failureStage: search.failureStage,
    login: search.login,
  }
  const identity = ['monitor', ...source.key, accountScope]
  const update = (patch: Partial<ObservationSearch>) => onSearch({ ...search, anchor, ...patch })
  const clock = useMonitorClock()
  useEffect(() => {
    if (view === 'records' && localDay(new Date(anchor)) !== clock.day)
      onSearch(
        {
          ...search,
          anchor: new Date(clock.now).toISOString(),
          cursor: undefined,
          evidenceCursor: undefined,
          period: undefined,
        },
        true,
      )
  }, [anchor, clock.day, clock.now, onSearch, search])
  const records = useQuery({
    queryKey: [...identity, 'records', window, cursor],
    queryFn:
      accountScope && view === 'records'
        ? () => source.records(window, { accountScope }, cursor)
        : skipToken,
  })
  const detail = useQuery({
    queryKey: [...identity, 'record', window, recordId],
    queryFn:
      accountScope && recordId
        ? () => source.record(recordId, window, { accountScope })
        : skipToken,
  })
  const parents = search.recordParents ?? []
  const openRecord = (id: string) =>
    update({
      recordId: id,
      recordTab: 'overview',
      recordParents: recordId ? [...parents, recordId].slice(-8) : [],
    })
  const back =
    recordId && (findingId || parents.length)
      ? () =>
          update({
            recordId: parents.at(-1),
            recordParents: parents.slice(0, -1),
            recordTab: 'related',
          })
      : undefined
  const recordPanel = recordId && (
    <ObservationPanel
      title={detail.data ? source.recordTitle(detail.data) : t('monitor.details')}
      onBack={back}
      navigationKey={recordId}
      openerId={findingId ? `finding:${findingId}` : `record:${parents[0] ?? recordId}`}
      onClose={() =>
        update({
          findingId: undefined,
          evidenceCursor: undefined,
          recordId: undefined,
          recordParents: undefined,
          recordTab: undefined,
          evidenceScroll: undefined,
          returnRecordId: undefined,
        })
      }
    >
      {detail.isPending && <p>{t('logger.loading')}</p>}
      {detail.isError && (
        <Button ghost onClick={() => void detail.refetch()}>
          {t('monitor.queryError')} · {t('monitor.retry')}
        </Button>
      )}
      {detail.isSuccess && !detail.data && <p>{t('logger.invisible')}</p>}
      {detail.data &&
        source.renderRecord(detail.data, {
          tab: search.recordTab ?? 'overview',
          onTab: (tab) =>
            update({ recordTab: tab === 'raw' || tab === 'related' ? tab : 'overview' }),
          onRelated: openRecord,
        })}
    </ObservationPanel>
  )
  return (
    <section className={s.section}>
      <SourceToolbar
        key={`${view}:${requestId ?? ''}:${search.day ?? ''}`}
        view={view}
        requestId={requestId}
        onView={(view) =>
          update({
            view,
            cursor: undefined,
            findingId: undefined,
            evidenceCursor: undefined,
            recordId: undefined,
            recordParents: undefined,
          })
        }
        day={search.day}
        onApply={(requestId, day) =>
          update({ requestId, day, cursor: undefined, recordId: undefined })
        }
      />
      {view === 'findings' ? (
        <FindingBrowser
          source={source}
          search={{ ...search, anchor }}
          onSearch={onSearch}
          recordPanel={recordPanel}
          onRecord={(entry, next) =>
            onSearch({
              ...next,
              recordId: source.recordIdentity(entry),
              recordTab: 'overview',
              recordParents: [],
            })
          }
        />
      ) : (
        <>
          {source.renderFilters(search, onSearch)}
          <p className={s.text}>
            {t('monitor.timezone')} · {Intl.DateTimeFormat().resolvedOptions().timeZone}
          </p>
          {records.isPending && <p>{t('logger.loading')}</p>}
          {records.isError && (
            <Button
              ghost
              onClick={() => {
                if (cursor) update({ cursor: undefined })
                else void records.refetch()
              }}
            >
              {t('monitor.queryError')} · {t('monitor.retry')}
            </Button>
          )}
          {records.data && (
            <MonitorGroups<ObservationRecord>
              listClass={s.list}
              entries={records.data.entries}
              groups={records.data.groups}
              periodOf={(item) => occurrencePeriod(item.occurredAt, periods)}
              render={(item) => (
                <li
                  key={source.recordIdentity(item)}
                  data-monitor-focus-id={`record:${source.recordIdentity(item)}`}
                >
                  <Button
                    ghost
                    noBorder
                    width='w-full'
                    className={s.row}
                    onClick={() => openRecord(source.recordIdentity(item))}
                  >
                    <span className={s.rowContent}>
                      <span className={s.record}>
                        <span className={s.title}>{source.recordTitle(item)}</span>
                        <span className={s.text}>{source.recordIdentity(item)}</span>
                      </span>
                      <time className={s.text} dateTime={item.occurredAt}>
                        {new Date(item.occurredAt).toLocaleString(locale)} ›
                      </time>
                    </span>
                  </Button>
                </li>
              )}
            />
          )}
          {records.data?.entries.length === 0 && (
            <p className={s.empty}>{t('monitor.emptyRecords')}</p>
          )}
          {(cursor || records.data?.hasNextPage) && (
            <div className={s.buttons}>
              <Button
                ghost
                size='small'
                disabled={!cursor}
                onClick={() => update({ cursor: undefined })}
              >
                {t('logger.first')}
              </Button>
              {records.data?.hasNextPage && (
                <Button
                  ghost
                  size='small'
                  onClick={() => update({ cursor: records.data?.endCursor ?? undefined })}
                >
                  {t('logger.next')}
                </Button>
              )}
            </div>
          )}
          {recordPanel}
        </>
      )}
    </section>
  )
}
