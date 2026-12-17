import { skipToken, useQuery } from '@tanstack/react-query'
import { type SubmitEvent, useEffect, useRef, useState } from 'react'

import { GraphQLRequestError } from '~/graphql/client'
import useTrans from '~/hooks/useTrans'
import useAccount from '~/stores/account/hooks'
import ObserverGroups from '~/unit/ObserverGroups'
import { categoryLabel, severityLabel, suggestionLabel } from '~/unit/ObserverGroups/finding'
import FindingImpact from '~/unit/ObserverGroups/FindingImpact'
import { localDay, observerPeriods, occurrencePeriod } from '~/unit/ObserverGroups/periods'

import RecordDetails from './RecordDetails'
import useSalon from './salon'
import { type ObservationSearch, validateObservationSearch } from './search'
import type { ObservationRecord, ObservationSource } from './sources'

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
  const periods = observerPeriods(localDay(new Date(anchor)))
  const { view = 'findings', cursor, findingId, evidenceCursor, recordId, requestId } = search
  const window = { anchor, periods, requestId }
  const time = (value: string) => new Date(value).toLocaleString(locale)
  const identity = ['observer', ...source.key, accountScope]
  const update = (patch: Partial<ObservationSearch>) => onSearch({ ...search, anchor, ...patch })

  const findings = useQuery({
    queryKey: [...identity, 'findings', periods, cursor],
    queryFn:
      accountScope && view === 'findings' && !findingId
        ? () => source.findings(window, { accountScope }, cursor)
        : skipToken,
  })

  const records = useQuery({
    queryKey: [...identity, 'records', window, cursor],
    queryFn:
      accountScope && view === 'records' && !recordId
        ? () => source.records(window, { accountScope }, cursor)
        : skipToken,
  })

  const detail = useQuery({
    queryKey: [...identity, 'record', window, recordId],
    queryFn:
      accountScope && view === 'records' && recordId
        ? () => source.record(recordId, window, { accountScope })
        : skipToken,
  })

  const finding = useQuery({
    queryKey: [...identity, 'finding', findingId],
    queryFn:
      accountScope && view === 'findings' && findingId
        ? () => source.finding(findingId, { accountScope })
        : skipToken,
  })

  const currentFinding = finding.data
  const token = currentFinding?.snapshotToken
  const evidence = useQuery({
    queryKey: [...identity, 'evidence', findingId, token, evidenceCursor],
    queryFn:
      accountScope && findingId && token && view === 'findings'
        ? () => source.evidence(findingId, token, { accountScope }, evidenceCursor)
        : skipToken,
    enabled: !finding.isFetching,
    retry: (attempt, error) => !staleEvidence(error) && attempt < 3,
  })

  const recovery = useRef<string | undefined>(undefined)
  const { refetch: refreshFinding } = finding
  const { refetch: refreshEvidence } = evidence

  useEffect(() => {
    if (evidence.isSuccess && evidence.isFetchedAfterMount && !evidence.isFetching) {
      recovery.current = undefined
    }
    if (!findingId || !staleEvidence(evidence.error) || recovery.current === findingId) return

    recovery.current = findingId
    void refreshFinding().then(({ data }) => {
      if (!evidenceCursor && data?.snapshotToken === token) {
        void refreshEvidence({ cancelRefetch: false })
      }
    })
    if (evidenceCursor) onSearch({ ...search, anchor, evidenceCursor: undefined }, true)
  }, [
    anchor,
    evidence.error,
    evidence.isFetchedAfterMount,
    evidence.isFetching,
    evidence.isSuccess,
    evidenceCursor,
    findingId,
    onSearch,
    refreshEvidence,
    refreshFinding,
    search,
    token,
  ])

  const choose = (next: typeof view) =>
    update({
      view: next,
      cursor: undefined,
      findingId: undefined,
      evidenceCursor: undefined,
      recordId: undefined,
    })

  function submit(event: SubmitEvent<HTMLFormElement>) {
    event.preventDefault()
    const fields = Object.fromEntries(new FormData(event.currentTarget))
    const filters = validateObservationSearch(fields)
    update({ recordId: filters?.recordId, requestId: filters?.requestId, cursor: undefined })
  }

  const page = view === 'findings' ? findings.data : records.data
  const status =
    view === 'findings'
      ? findingId
        ? token && !finding.isFetching && !finding.isError
          ? evidence
          : finding
        : findings
      : recordId
        ? detail
        : records

  return (
    <section className={s.section}>
      <div className={s.buttons}>
        <button type='button' aria-pressed={view === 'findings'} onClick={() => choose('findings')}>
          {t('logger.findings')}
        </button>
        <button type='button' aria-pressed={view === 'records'} onClick={() => choose('records')}>
          {t(source.recordsLabel)}
        </button>
      </div>
      {view === 'records' && (
        <form className={s.controls} onSubmit={submit} key={JSON.stringify([recordId, requestId])}>
          <label>
            {t(source.recordIdLabel)}{' '}
            <input
              name='recordId'
              defaultValue={recordId}
              className={s.input}
              maxLength={36}
              pattern='[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}'
            />
          </label>
          <label>
            {t('logger.httpId')}{' '}
            <input name='requestId' defaultValue={requestId} className={s.input} maxLength={128} />
          </label>
          <button type='submit'>{t('mcp_insights.apply')}</button>
        </form>
      )}
      {status.isPending && <p>{t('logger.loading')}</p>}
      {status.isError && (
        <button
          type='button'
          onClick={() => {
            if (findingId) {
              update({ evidenceCursor: undefined })
              void finding.refetch()
              if (!evidenceCursor && token) void evidence.refetch()
            } else {
              if (cursor && !recordId) update({ cursor: undefined })
              else void status.refetch()
            }
          }}
        >
          {t('logger.queryError')}
        </button>
      )}
      {view === 'findings' && !findingId && findings.data && (
        <ObserverGroups
          listClass={s.list}
          entries={findings.data.entries}
          groups={findings.data.groups}
          periodOf={(item) => item.period}
          render={(item) => (
            <li key={item.findingId}>
              <button
                type='button'
                className={s.row}
                onClick={() => {
                  update({ findingId: item.findingId, evidenceCursor: undefined })
                }}
              >
                <strong>{item.title}</strong>
                <span className='block text-sm'>
                  {t(categoryLabel[item.category])} · {t(severityLabel[item.severity])} ·{' '}
                  <FindingImpact impact={item.impact} />
                </span>
                <span className={s.text}>
                  {time(item.firstSeenAt)} – {time(item.lastSeenAt)}
                </span>
              </button>
            </li>
          )}
        />
      )}
      {view === 'findings' && findingId && (
        <div className='grid gap-5 lg:grid-cols-2'>
          <div>
            <button
              type='button'
              onClick={() => update({ findingId: undefined, evidenceCursor: undefined })}
            >
              {t('logger.findingBack')}
            </button>
            <h2>{currentFinding?.title}</h2>
            {finding.isSuccess && !currentFinding && <p>{t('logger.invisible')}</p>}
            {currentFinding && (
              <>
                <FindingImpact impact={currentFinding.impact} />
                <p>
                  {t('observer.trigger')} · {currentFinding.reason}
                </p>
                {suggestionLabel[currentFinding.category] && (
                  <p>{t(suggestionLabel[currentFinding.category]!)}</p>
                )}
              </>
            )}
          </div>
          <div className='min-w-0'>
            <h3>{t('logger.findingEvidence')}</h3>
            {evidence.data?.evidenceExpired && <p>{t('logger.findingEvidenceExpired')}</p>}
            {evidence.data?.entries.map((entry) => (
              <details key={'eventId' in entry ? entry.eventId : entry.callId}>
                <summary>
                  {'event' in entry ? entry.event : entry.tool} · {time(entry.occurredAt)}
                </summary>
                <RecordDetails record={entry} />
              </details>
            ))}
            {evidence.data?.hasNextPage && (
              <button
                type='button'
                onClick={() => update({ evidenceCursor: evidence.data?.endCursor ?? undefined })}
              >
                {t('logger.next')}
              </button>
            )}
          </div>
        </div>
      )}
      {view === 'records' && !recordId && records.data && (
        <ObserverGroups<ObservationRecord>
          listClass={s.list}
          entries={records.data.entries}
          groups={records.data.groups}
          periodOf={(item) => occurrencePeriod(item.occurredAt, periods)}
          render={(item) => {
            const id = 'eventId' in item ? item.eventId : item.callId
            return (
              <li key={id}>
                <button type='button' className={s.row} onClick={() => update({ recordId: id })}>
                  {'event' in item ? item.event : item.tool} · {time(item.occurredAt)}
                </button>
              </li>
            )
          }}
        />
      )}
      {recordId && (
        <>
          <button type='button' onClick={() => update({ recordId: undefined })}>
            {t('mcp_insights.back_traces')}
          </button>
          {detail.isSuccess && !detail.data && <p>{t('logger.invisible')}</p>}
          {detail.data && <RecordDetails record={detail.data} />}
        </>
      )}
      {!recordId && !findingId && page?.entries.length === 0 && <p>{t('logger.empty')}</p>}
      {!recordId && !findingId && (cursor || page?.hasNextPage) && (
        <div className={s.buttons}>
          <button type='button' disabled={!cursor} onClick={() => update({ cursor: undefined })}>
            {t('logger.first')}
          </button>
          <button
            type='button'
            disabled={!page?.hasNextPage}
            onClick={() => update({ cursor: page?.endCursor ?? undefined })}
          >
            {t('logger.next')}
          </button>
        </div>
      )}
    </section>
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
