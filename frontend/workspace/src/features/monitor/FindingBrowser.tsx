import { skipToken, useQuery } from '@tanstack/react-query'
import { type ReactNode, useEffect, useRef, useState } from 'react'

import { GraphQLRequestError } from '~/graphql/client'
import useTrans from '~/hooks/useTrans'
import useAccount from '~/stores/account/hooks'
import Button from '~/ui/Buttons/Button'
import { categoryLabel, severityLabel } from '~/unit/MonitorGroups/finding'
import FindingImpact from '~/unit/MonitorGroups/FindingImpact'
import { localDay, monitorPeriods } from '~/unit/MonitorGroups/periods'

import type { TFindingSource } from './finding-source'
import { findingTitle } from './finding-title'
import FindingFilters from './FindingFilters'
import FindingGroups from './FindingGroups'
import FindingSummary from './FindingSummary'
import ObservationPanel from './ObservationPanel'
import useSalon from './salon'
import type { ObservationSearch } from './search'
import { staleMonitorCursor } from './stale-cursor'
import useMonitorClock from './useMonitorClock'

export default function FindingBrowser<TEntry extends { occurredAt: string }>({
  source,
  search,
  onSearch,
  onRecord,
  recordPanel,
}: {
  source: TFindingSource<TEntry>
  search: ObservationSearch
  onSearch: (value: ObservationSearch, replace?: boolean) => void
  onRecord: (entry: TEntry, next: ObservationSearch) => void
  recordPanel?: ReactNode
}) {
  const s = useSalon()
  const { t, locale } = useTrans()
  const { accountScope } = useAccount()
  const [initialAnchor] = useState(() => new Date().toISOString())
  const anchor = search.anchor ?? initialAnchor
  const clock = useMonitorClock()
  useEffect(() => {
    if (localDay(new Date(anchor)) !== clock.day)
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
  const periods = monitorPeriods(localDay(new Date(anchor)))
  const base = {
    anchor,
    periods,
    status: search.findingStatus ?? ('OPEN' as const),
    sort: search.findingSort ?? ('RECENT' as const),
    includeInactive: search.history ?? false,
  }
  const context = { accountScope: accountScope ?? '' }
  const identity = ['monitor', ...source.key, accountScope, 'findings']
  const update = (patch: Partial<ObservationSearch>, replace?: boolean) =>
    onSearch({ ...search, anchor, ...patch }, replace)
  const groups = useQuery({
    queryKey: [...identity, 'groups', base],
    queryFn: accountScope ? () => source.groups(base, context) : skipToken,
  })
  const period =
    search.period ??
    groups.data?.groups.find((group) => group.count > 0)?.period ??
    groups.data?.groups[0]?.period
  const window = { ...base, period }
  const list = useQuery({
    queryKey: [...identity, 'list', window, search.cursor],
    queryFn:
      accountScope && period ? () => source.findings(window, context, search.cursor) : skipToken,
  })
  const finding = useQuery({
    queryKey: [...identity, 'detail', search.findingId, clock.day],
    queryFn:
      accountScope && search.findingId
        ? () => source.finding(search.findingId!, context)
        : skipToken,
  })
  const token = finding.data?.snapshotToken
  const evidence = useQuery({
    queryKey: [...identity, 'evidence', search.findingId, token, search.evidenceCursor],
    queryFn:
      accountScope && search.findingId && token
        ? () => source.evidence(search.findingId!, token, context, search.evidenceCursor)
        : skipToken,
    enabled: !finding.isFetching,
    retry: (attempt, error) => !staleEvidence(error) && attempt < 3,
  })
  const [replacement, setReplacement] = useState<{ id: string; token: string }>()
  const recovery = useRef<string | undefined>(undefined)
  const evidenceList = useRef<HTMLUListElement>(null)
  const { refetch: refreshFinding } = finding
  const { refetch: refreshEvidence } = evidence
  useEffect(() => {
    if (evidence.isSuccess && evidence.isFetchedAfterMount && !evidence.isFetching)
      recovery.current = undefined
    if (
      !search.findingId ||
      !staleEvidence(evidence.error) ||
      recovery.current === search.findingId
    )
      return
    recovery.current = search.findingId
    void refreshFinding().then(({ data }) => {
      if (data?.snapshotToken && data.snapshotToken !== token)
        setReplacement({ id: search.findingId!, token: data.snapshotToken })
      if (!search.evidenceCursor && data?.snapshotToken === token)
        void refreshEvidence({ cancelRefetch: false })
    })
    if (search.evidenceCursor) onSearch({ ...search, anchor, evidenceCursor: undefined }, true)
  }, [
    anchor,
    evidence.error,
    evidence.isFetchedAfterMount,
    evidence.isFetching,
    evidence.isSuccess,
    onSearch,
    refreshEvidence,
    refreshFinding,
    search,
    token,
  ])
  const time = (value: string) => new Date(value).toLocaleString(locale)
  return (
    <>
      <FindingFilters search={search} onSearch={(value) => onSearch({ ...value, anchor })} />
      {groups.isPending && <p>{t('logger.loading')}</p>}
      {groups.isError && (
        <Button ghost onClick={() => void groups.refetch()}>
          {t('monitor.queryError')} · {t('monitor.retry')}
        </Button>
      )}
      {groups.data && (
        <>
          <p className={s.text}>
            {t('monitor.findings')} · {Intl.NumberFormat(locale).format(groups.data.total)}
          </p>
          <FindingGroups
            groups={groups.data.groups}
            selected={period}
            selectedCount={list.isSuccess && list.data ? list.data.total : undefined}
            onSelect={(period) => update({ period, cursor: undefined })}
          >
            {list.isPending && <p>{t('logger.loading')}</p>}
            {list.isError && (
              <Button
                ghost
                onClick={() => {
                  if (staleMonitorCursor(list.error)) update({ cursor: undefined })
                  else void list.refetch()
                }}
              >
                {t(
                  staleMonitorCursor(list.error)
                    ? 'monitor.listSnapshotChanged'
                    : 'monitor.queryError',
                )}{' '}
                · {t('monitor.retry')}
              </Button>
            )}
            <ul className={s.list}>
              {list.data?.entries.map((item) => (
                <li key={item.findingId} data-monitor-focus-id={`finding:${item.findingId}`}>
                  <Button
                    ghost
                    noBorder
                    width='w-full'
                    className={s.row}
                    onClick={() =>
                      update({
                        findingId: item.findingId,
                        evidenceCursor: undefined,
                        recordId: undefined,
                        evidenceScroll: undefined,
                        returnRecordId: undefined,
                      })
                    }
                  >
                    <span className={s.rowContent}>
                      <span className={s.record}>
                        <strong className={s.title}>{findingTitle(item, t)}</strong>
                        <span className={s.text}>
                          {t(categoryLabel[item.category])} · {t(severityLabel[item.severity])} ·{' '}
                          <FindingImpact impact={item.impact} />
                        </span>
                      </span>
                      <time className={s.text} dateTime={item.lastSeenAt}>
                        {time(item.lastSeenAt)}
                      </time>
                    </span>
                  </Button>
                </li>
              ))}
            </ul>
            {list.data?.entries.length === 0 && (
              <p className={s.empty}>{t('monitor.emptyFindings')}</p>
            )}
            {(search.cursor || list.data?.hasNextPage) && (
              <div className={s.buttons}>
                <Button
                  ghost
                  size='small'
                  disabled={!search.cursor}
                  onClick={() => update({ cursor: undefined })}
                >
                  {t('logger.first')}
                </Button>
                {list.data?.hasNextPage && (
                  <Button
                    ghost
                    size='small'
                    onClick={() => update({ cursor: list.data?.endCursor ?? undefined })}
                  >
                    {t('logger.next')}
                  </Button>
                )}
              </div>
            )}
          </FindingGroups>
        </>
      )}
      {search.recordId
        ? recordPanel
        : search.findingId && (
            <ObservationPanel
              title={finding.data ? findingTitle(finding.data, t) : t('monitor.findings')}
              navigationKey={search.findingId}
              openerId={`finding:${search.findingId}`}
              initialScroll={search.evidenceScroll}
              focusRecord={search.returnRecordId}
              onClose={() =>
                update({
                  findingId: undefined,
                  evidenceCursor: undefined,
                  recordId: undefined,
                  evidenceScroll: undefined,
                  returnRecordId: undefined,
                })
              }
            >
              {finding.isPending && <p>{t('logger.loading')}</p>}
              {finding.isError && (
                <Button ghost onClick={() => void finding.refetch()}>
                  {t('monitor.queryError')} · {t('monitor.retry')}
                </Button>
              )}
              {finding.isSuccess && !finding.data && <p>{t('logger.invisible')}</p>}
              {finding.data && <FindingSummary finding={finding.data} />}
              <h3 className={s.evidenceTitle}>{t('logger.findingEvidence')}</h3>
              {evidence.isPending && token && <p>{t('logger.loading')}</p>}
              {evidence.isError && (
                <Button
                  ghost
                  onClick={() => {
                    update({ evidenceCursor: undefined })
                    void finding.refetch()
                    void evidence.refetch()
                  }}
                >
                  {t('monitor.queryError')} · {t('monitor.retry')}
                </Button>
              )}
              {replacement?.id === search.findingId &&
                replacement.token === token &&
                evidence.isSuccess &&
                !evidence.isFetching && <p role='status'>{t('monitor.evidenceSnapshotChanged')}</p>}
              {evidence.data?.evidenceComplete === false && (
                <p>{t('monitor.evidenceIncomplete')}</p>
              )}
              {evidence.data?.evidenceExpired && <p>{t('logger.findingEvidenceExpired')}</p>}
              <ul className={s.list} ref={evidenceList}>
                {evidence.data?.entries.map((entry) => (
                  <li
                    key={source.evidenceIdentity(entry)}
                    data-monitor-record-id={source.evidenceIdentity(entry)}
                  >
                    <Button
                      ghost
                      noBorder
                      width='w-full'
                      className={s.row}
                      onClick={() =>
                        onRecord(entry, {
                          ...search,
                          anchor,
                          evidenceScroll:
                            evidenceList.current?.closest('[data-drawer-scroll-container]')
                              ?.scrollTop ?? 0,
                          returnRecordId: source.evidenceIdentity(entry),
                        })
                      }
                    >
                      <span className={s.rowContent}>
                        <span className={s.evidenceIdentity}>{source.evidenceTitle(entry)}</span>
                        <time className={s.evidenceTime} dateTime={entry.occurredAt}>
                          {time(entry.occurredAt)} ›
                        </time>
                      </span>
                    </Button>
                    {source.renderEvidenceContext?.(entry)}
                  </li>
                ))}
              </ul>
              {evidence.data?.hasNextPage && (
                <Button
                  ghost
                  size='small'
                  onClick={() =>
                    update({
                      evidenceCursor: evidence.data?.endCursor ?? undefined,
                      evidenceScroll: undefined,
                      returnRecordId: undefined,
                    })
                  }
                >
                  {t('logger.next')}
                </Button>
              )}
            </ObservationPanel>
          )}
    </>
  )
}

function staleEvidence(error: unknown) {
  return (
    error instanceof GraphQLRequestError &&
    error.errors.some(
      ({ extensions }) =>
        extensions?.code === 'finding_snapshot_stale' ||
        extensions?.code === 'invalid_finding_cursor',
    )
  )
}
