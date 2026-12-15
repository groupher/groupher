import KanbanIcon from '@groupher/icons/site/Kanban'
import { useQuery } from '@tanstack/react-query'
import { lazy, Suspense, useState } from 'react'

import useTrans from '~/hooks/useTrans'
import { Q } from '~/query'
import useCommunity from '~/stores/community/hooks'
import Drawer from '~/ui/Drawer'
import Facepile from '~/ui/Facepile'

import ParticipationCount from './ParticipationCount'
import useSalon from './salon'

const Panel = lazy(() => import('./Panel'))

export default function BoardHeader({ internal = false }: { internal?: boolean }) {
  const { slug } = useCommunity()
  const { t } = useTrans()
  const s = useSalon()
  const [open, setOpen] = useState(false)
  const query = useQuery(Q.ticket.boardFeedback(slug))
  const board = query.isError ? undefined : query.data
  const summary = board?.participation
  return (
    <div className={s.board}>
      <h3 className={s.count}>
        <KanbanIcon className='size-4 fill-current' aria-hidden />
        {t(internal ? 'ticket.feedback.public' : 'ticket.feedback.board')} {board?.ticketsCount}
      </h3>
      <div className={s.nav}>
        {summary?.state === 'READY' && (
          <Facepile
            size='medium'
            users={(summary.previewUsers ?? []).map((u) => ({
              ...u,
              nickname: u.nickname ?? u.login,
              avatar: u.avatar ?? undefined,
            }))}
            total={summary.participantsCount}
            limit={6}
            showMore={false}
            cardMode='static'
          />
        )}
        <ParticipationCount
          summary={summary}
          failed={query.isError}
          open={() => setOpen(true)}
          retry={() => void query.refetch()}
        />
        <button type='button' className={s.button} onClick={() => setOpen(true)}>
          {t('ticket.feedback.more')}
        </button>
      </div>
      <Drawer show={open} onClose={() => setOpen(false)}>
        {open && (
          <Suspense fallback={t('ticket.feedback.pending')}>
            <Panel
              community={slug}
              title={t('ticket.feedback.board')}
              onClose={() => setOpen(false)}
            />
          </Suspense>
        )}
      </Drawer>
    </div>
  )
}
