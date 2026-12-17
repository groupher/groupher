import useTrans from '~/hooks/useTrans'
import ObserverGroups from '~/unit/ObserverGroups'
import { occurrencePeriod } from '~/unit/ObserverGroups/periods'

import Detail from './Detail'
import FilterInput from './FilterInput'
import { inclusiveEndDate, exclusiveEndDate } from './filters'
import Histogram from './Histogram'
import useSalon from './salon'
import type { TLogProps } from './spec'
import useLogic from './useLogic'

export default function Logger(props: TLogProps) {
  const s = useSalon()
  const { t } = useTrans()
  const state = useLogic(props)
  if (state.gate.loading) return <p className='p-6'>{t('logger.loadingPermissions')}</p>
  if (state.gate.error) return <p className='p-6'>{t('logger.permissionError')}</p>
  if (!state.allowed) return <p className='p-6'>{t('logger.denied')}</p>
  if (state.login && !state.userAllowed)
    return (
      <div className='p-6'>
        <p>{t('logger.userDenied')}</p>
        <button type='button' onClick={() => state.setLogin('')}>
          {t('logger.clearUser')}
        </button>
      </div>
    )
  if (state.invalidFilter)
    return (
      <div className='p-6'>
        <p>{t('logger.invalidFilter')}</p>
        <button
          type='button'
          onClick={() =>
            props.onSearch({
              login: undefined,
              ticketId: undefined,
              operationRef: undefined,
              jobId: undefined,
              after: undefined,
              before: undefined,
              selectedAfter: undefined,
              selectedBefore: undefined,
              cursor: undefined,
            })
          }
        >
          {t('logger.clearFilters')}
        </button>
      </div>
    )
  const entries = state.list.data?.pagedCommunityLogs?.entries ?? []
  const buckets =
    state.stats.data?.communityLogStats?.buckets
      ?.filter((b) => b != null)
      .map((b) => ({ ...b, day: String(b.day) })) ?? []
  const retainedAfter =
    state.stats.data?.communityLogStats?.retainedAfter ??
    state.list.data?.pagedCommunityLogs?.retainedAfter
  return (
    <section className={s.wrapper}>
      <h1 className='text-xl font-semibold'>
        {t('logger.logs')} · {state.slug}
      </h1>
      {state.stats.isError ? (
        <button type='button' onClick={() => state.stats.refetch()}>
          {t('logger.statsError')}
        </button>
      ) : (
        <Histogram selection={state.selection} buckets={buckets} onSelect={state.setSelection} />
      )}
      <div className={s.filters}>
        <label>
          {t('observer.eventId')}{' '}
          <FilterInput
            uuid
            value={props.search.eventId ?? ''}
            onCommit={(value) => state.update({ eventId: value })}
          />
        </label>

        <label>
          {t('logger.jobId')}
          <FilterInput
            jobId
            value={props.search.jobId ?? ''}
            onCommit={(jobId) => state.update({ jobId })}
          />
        </label>
        <label>
          {t('logger.overview')}
          <select
            className={s.input}
            value={String(
              (Date.parse(state.window.before) - Date.parse(state.window.after)) / 86_400_000,
            )}
            onChange={(e) => {
              const before = new Date().toISOString()
              const after = new Date(
                new Date(before).getTime() - Number(e.target.value) * 86400000,
              ).toISOString()
              state.setWindow({ after, before })
            }}
          >
            {![7, 30].includes(
              (Date.parse(state.window.before) - Date.parse(state.window.after)) / 86_400_000,
            ) && (
              <option
                value={String(
                  (Date.parse(state.window.before) - Date.parse(state.window.after)) / 86_400_000,
                )}
              >
                {t('logger.custom')}
              </option>
            )}
            <option value='7'>7 {t('logger.days')}</option>
            <option value='30'>30 {t('logger.days')}</option>
          </select>
        </label>
        <label>
          {t('logger.community')}
          <input
            className={s.input}
            defaultValue={state.slug}
            onKeyDown={(e) => {
              if (e.key === 'Enter') props.onCommunity(e.currentTarget.value.trim())
            }}
          />
        </label>
        <label>
          {t('logger.component')}
          <select
            className={s.input}
            value={props.search.component ?? ''}
            onChange={(e) => state.update({ component: e.target.value })}
          >
            <option value=''>{t('logger.all')}</option>
            <option value='command'>{t('logger.command')}</option>
            <option value='ticket_projection'>{t('logger.ticketProjection')}</option>
          </select>
        </label>
        <label htmlFor='logger-http-request-id'>
          {t('logger.httpId')}
          <FilterInput
            id='logger-http-request-id'
            value={props.search.httpRequestId ?? ''}
            onCommit={(httpRequestId) => state.update({ httpRequestId })}
          />
        </label>
        <label htmlFor='logger-operation-ref'>
          {t('logger.operation')}
          <FilterInput
            id='logger-operation-ref'
            uuid
            value={props.search.operationRef ?? ''}
            onCommit={(operationRef) => state.update({ operationRef })}
          />
        </label>
        <label htmlFor='logger-user-login'>
          {t('logger.user')}
          <FilterInput
            id='logger-user-login'
            disabled={!state.userAllowed}
            value={state.login}
            onCommit={state.setLogin}
          />
        </label>
        <label htmlFor='logger-ticket-id'>
          {t('logger.ticket')}
          <FilterInput
            id='logger-ticket-id'
            uuid
            value={state.ticketId}
            onCommit={state.setTicketId}
          />
        </label>
        <label>
          {t('logger.level')}
          <select
            className={s.input}
            value={state.level}
            onChange={(e) => state.setLevel(e.target.value)}
          >
            <option value=''>{t('logger.all')}</option>
            <option value='info'>{t('logger.info')}</option>
            <option value='warning'>{t('logger.warning')}</option>
            <option value='error'>{t('logger.error')}</option>
          </select>
        </label>
        <label>
          {t('logger.start')}
          <input
            className={s.input}
            type='date'
            value={(state.selection?.after ?? state.window.after).slice(0, 10)}
            onChange={(e) => {
              if (e.target.value)
                state.setSelection({
                  after: new Date(e.target.value).toISOString(),
                  before: state.selection?.before ?? state.window.before,
                })
            }}
          />
        </label>
        <label>
          {t('logger.end')}
          <input
            className={s.input}
            type='date'
            value={inclusiveEndDate(state.selection?.before ?? state.window.before)}
            onChange={(e) => {
              if (e.target.value)
                state.setSelection({
                  after: state.selection?.after ?? state.window.after,
                  before: exclusiveEndDate(e.target.value),
                })
            }}
          />
        </label>
        <button type='button' onClick={() => state.setSelection(undefined)}>
          {t('logger.clear')}
        </button>
        <button type='button' onClick={state.refresh}>
          {t('logger.refresh')}
        </button>
      </div>
      {retainedAfter && (
        <p className='text-sm'>
          {t('logger.retention')} {retainedAfter} UTC
        </p>
      )}
      {state.selection && (
        <p>
          {state.selection.after} — {state.selection.before} UTC
        </p>
      )}
      {state.emptySelection ? (
        <p>{t('logger.empty')}</p>
      ) : state.list.isError ? (
        <button type='button' onClick={() => state.list.refetch()}>
          {t('logger.queryError')}
        </button>
      ) : state.list.isPending ? (
        <p>{t('logger.loading')}</p>
      ) : entries.length === 0 ? (
        <p>{t('logger.empty')}</p>
      ) : (
        <ObserverGroups
          listClass='space-y-3 py-2'
          entries={entries}
          groups={state.list.data?.pagedCommunityLogs?.groups}
          periodOf={(entry) => occurrencePeriod(entry.occurredAt, state.periods)}
          render={(entry) => (
            <li key={entry.eventId}>
              <div className='flex items-center gap-3 text-sm text-neutral-500'>
                <time dateTime={entry.occurredAt}>
                  {new Date(entry.occurredAt).toLocaleString()}
                </time>
                <span>{entry.level}</span>
                {entry.durationMs != null && <span>{entry.durationMs} ms</span>}
              </div>
              <Detail
                title={entry.event}
                community={state.slug}
                eventId={entry.eventId}
                filter={state.filter}
              />
            </li>
          )}
        />
      )}
      <div className='flex gap-4'>
        <button type='button' onClick={() => state.setCursor(undefined)}>
          {t('logger.first')}
        </button>
        <button
          type='button'
          disabled={!state.list.data?.pagedCommunityLogs?.hasNextPage}
          onClick={() =>
            state.setCursor(state.list.data?.pagedCommunityLogs?.endCursor ?? undefined)
          }
        >
          {t('logger.next')}
        </button>
      </div>
    </section>
  )
}
