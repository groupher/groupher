'use client'

/* *
 * KanbanThread
 *
 */

import { lazy, Suspense, useState } from 'react'

import { KANBAN_LAYOUT } from '~/const/layout'
import useLayout from '~/hooks/useLayout'
import useTrans from '~/hooks/useTrans'
import type { TTicketFilter } from '~/spec'

import ClassicLayout from './ClassicLayout'
import BoardHeader from './Feedback/BoardHeader'
import useSalon from './salon'
import TicketCaseList from './TicketCaseList'
import TicketFilters from './TicketFilters'
import WaterfallLayout from './WaterfallLayout'

const Timeline = lazy(() => import('./Timeline'))

export default function KanbanThread({ internal = false }: { internal?: boolean }) {
  const s = useSalon()
  const { t } = useTrans()
  const [view, setView] = useState<'cards' | 'timeline'>('cards')
  const { kanbanLayout } = useLayout()
  const [ticketFilter, setTicketFilter] = useState<TTicketFilter>({})

  return (
    <div className={s.wrapper}>
      {!internal && (
        <div className={s.views} role='group' aria-label={t('ticket.board.view')}>
          {(['cards', 'timeline'] as const).map((item) => (
            <button
              type='button'
              key={item}
              aria-pressed={view === item}
              className={s.view(view === item)}
              onClick={() => setView(item)}
            >
              {t(item === 'cards' ? 'ticket.board.cards' : 'ticket.board.timeline')}
            </button>
          ))}
        </div>
      )}
      <BoardHeader internal={internal} />
      {internal && <TicketFilters value={ticketFilter} onChange={setTicketFilter} />}
      {!internal && view === 'timeline' ? (
        <Suspense fallback={<p>{t('ticket.board.loading')}</p>}>
          <Timeline filter={ticketFilter} />
        </Suspense>
      ) : internal && ticketFilter.type === 'CASE' ? (
        <TicketCaseList filter={ticketFilter} />
      ) : kanbanLayout === KANBAN_LAYOUT.WATERFALL ? (
        <WaterfallLayout internal={internal} ticketFilter={ticketFilter} />
      ) : (
        <ClassicLayout internal={internal} ticketFilter={ticketFilter} />
      )}
    </div>
  )
}
