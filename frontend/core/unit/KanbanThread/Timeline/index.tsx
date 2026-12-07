import { useState } from 'react'

import useTrans from '~/hooks/useTrans'
import type { TTicketFilter } from '~/spec'
import useCommunity from '~/stores/community/hooks'
import CommunityPreviewLink from '~/ui/CommunityPreviewLink'

import DependencyDescription from '../DependencyDescription'
import DependencyLines from './DependencyLines'
import { DAY, DAYS, WIDTH, dependencyKey, weekStart } from './geometry'
import useSalon from './salon'
import TimelineRow from './TimelineRow'
import useTimelinePage from './useTimelinePage'

export default function Timeline({ filter }: { filter: TTicketFilter }) {
  const { slug } = useCommunity()
  const { t } = useTrans()
  const s = useSalon()
  const [today, setToday] = useState(() => Date.now())
  const [start, setStart] = useState(() => weekStart(Date.now()) - 7 * DAY)
  const [selected, select] = useState<string | null>(null)
  const scheduled = useTimelinePage(slug, start, false, filter)
  const unscheduled = useTimelinePage(slug, start, true, filter)
  const scheduledPages = scheduled.isError ? [] : (scheduled.data?.pages ?? [])
  const unscheduledPages = unscheduled.isError ? [] : (unscheduled.data?.pages ?? [])
  const rows = scheduledPages.flatMap((p) => p.entries)
  const backlog = unscheduledPages.flatMap((p) => p.entries)
  const pages = [...scheduledPages, ...unscheduledPages]
  const edges = [
    ...new Map(
      pages.flatMap((p) => p.dependencies.map((e) => [dependencyKey(e), e] as const)),
    ).values(),
  ]
  const incoming = Map.groupBy(edges, (edge) => edge.successorId)
  const current = [...rows, ...backlog].find((r) => r.id === selected)
  const toggle = (id: string) => select(current?.id === id ? null : id)
  const date = (time: number) => new Date(time).toISOString().slice(0, 10)
  return (
    <section aria-label={t('ticket.board.timeline')}>
      <div className={s.toolbar}>
        <button
          type='button'
          className={s.control}
          aria-label={t('ticket.board.previous')}
          onClick={() => setStart(start - 7 * DAY)}
        >
          ‹
        </button>
        <strong>
          {date(start)} – {date(start + (DAYS - 1) * DAY)}
        </strong>
        <button
          type='button'
          className={s.control}
          aria-label={t('ticket.board.next')}
          onClick={() => setStart(start + 7 * DAY)}
        >
          ›
        </button>
        <button
          type='button'
          className={s.control}
          onClick={() => {
            const now = Date.now()
            setToday(now)
            setStart(weekStart(now) - 7 * DAY)
          }}
        >
          {t('ticket.board.today')}
        </button>
      </div>
      <div className={s.scroll}>
        <div style={{ width: `calc(13rem + ${WIDTH}px)` }}>
          <div className={s.header}>
            <span className={s.label}>{t('ticket.management.title')}</span>
            {[0, 1, 2, 3].map((i) => (
              <span key={i} className={s.week} style={{ width: WIDTH / 4 }}>
                {date(start + i * 7 * DAY)}
              </span>
            ))}
          </div>
          <div className='relative'>
            {rows.map((row) => (
              <TimelineRow
                key={row.id}
                row={row}
                community={slug}
                today={today}
                incoming={incoming.get(row.id) ?? []}
                start={start}
                selected={selected === row.id}
                onSelect={() => toggle(row.id)}
              />
            ))}
            <DependencyLines rows={rows} edges={edges} start={start} selected={selected} />
          </div>
        </div>
      </div>
      {scheduled.isSuccess && !rows.length && <p className={s.note}>{t('ticket.board.empty')}</p>}
      {!scheduled.isError && scheduled.hasNextPage && (
        <button
          type='button'
          className={s.control}
          disabled={scheduled.isFetchingNextPage}
          onClick={() => scheduled.fetchNextPage()}
        >
          {t('ticket.board.more')}
        </button>
      )}
      {current && (
        <aside className={s.note} aria-live='polite'>
          <strong>{current.title}</strong>
          {current.plannedStartAt && current.plannedEndAt && (
            <p>
              {t('ticket.card.planned_range', {
                start: current.plannedStartAt.slice(0, 10),
                end: current.plannedEndAt.slice(0, 10),
              })}
            </p>
          )}
          {(incoming.get(current.id) ?? []).map((edge) => (
            <p key={dependencyKey(edge)}>
              <DependencyDescription edge={edge} />
              {edge.waiting &&
                ' · ' +
                  t(
                    edge.successorEndpoint === 'START'
                      ? 'ticket.board.wait_start'
                      : 'ticket.board.wait_finish',
                  )}
            </p>
          ))}
        </aside>
      )}
      <section className={s.backlog}>
        <h3>{t('ticket.board.unscheduled')}</h3>
        {backlog.map((row) => (
          <div key={row.id}>
            <CommunityPreviewLink href={`/${slug}/ticket/${row.id}`} previewId={row.id}>
              #{row.id} {row.title}
            </CommunityPreviewLink>
            {incoming.has(row.id) && (
              <button
                type='button'
                className={s.control}
                aria-pressed={selected === row.id}
                onClick={() => toggle(row.id)}
              >
                {t('ticket.board.dependencies')}
              </button>
            )}
          </div>
        ))}
        {unscheduled.isSuccess && !backlog.length && <p>{t('ticket.board.none_unscheduled')}</p>}
        {!unscheduled.isError && unscheduled.hasNextPage && (
          <button
            type='button'
            className={s.control}
            disabled={unscheduled.isFetchingNextPage}
            onClick={() => unscheduled.fetchNextPage()}
          >
            {t('ticket.board.more')}
          </button>
        )}
      </section>
      {(scheduled.isPending || unscheduled.isPending) && (
        <p role='status'>{t('ticket.board.loading')}</p>
      )}
      {(scheduled.isError || unscheduled.isError) && (
        <button
          type='button'
          className={s.control}
          onClick={() => {
            if (scheduled.isError) void scheduled.refetch()
            if (unscheduled.isError) void unscheduled.refetch()
          }}
        >
          {t('operation.failed_retry')}
        </button>
      )}
    </section>
  )
}
