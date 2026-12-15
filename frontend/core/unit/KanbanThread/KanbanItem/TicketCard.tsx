import UpvoteIcon from '@groupher/icons/site/ArrowFatUp'
import CommentIcon from '@groupher/icons/site/ChatCircle'
import ViewedIcon from '@groupher/icons/site/Eye'
import type { FC } from 'react'

import { DSB_ROUTE } from '~/constant/route'
import useLayout from '~/hooks/useLayout'
import useTrans from '~/hooks/useTrans'
import { Link as PlatformLink } from '~/platform'
import type { TTicketViewModel } from '~/spec'
import useCommunity from '~/stores/community/hooks'
import CommunityPreviewLink from '~/ui/CommunityPreviewLink'
import Facepile from '~/ui/Facepile'

import useSalon from './salon/ticket_card'

type TProps = {
  viewModel: TTicketViewModel
  internal?: boolean
}

const STATUS_LABEL = {
  TODO: 'article.status.todo',
  WIP: 'article.status.wip',
  DONE: 'article.status.done',
} as const

const CARD_STATS = [
  { key: 'upvotesCount', label: 'ticket.stats.upvotes', Icon: UpvoteIcon },
  { key: 'commentsCount', label: 'ticket.stats.comments', Icon: CommentIcon },
  { key: 'views', label: 'ticket.stats.views', Icon: ViewedIcon },
] as const

const TicketCard: FC<TProps> = ({ viewModel, internal = false }) => {
  const { slug } = useCommunity()
  const { kanbanCardLayout } = useLayout()
  const { t } = useTrans()
  const s = useSalon()
  const { content: ticket, stats } = viewModel
  const { participation } = ticket.feedbackSummary
  const label = STATUS_LABEL[ticket.status as keyof typeof STATUS_LABEL]

  return (
    <article className={s.wrapper} data-card-layout={kanbanCardLayout}>
      <div className={s.meta}>
        <span className={s.number}>#{ticket.innerId}</span>
        <span className={s.status}>{label ? t(label) : ticket.status}</span>
      </div>
      {internal ? (
        <PlatformLink
          route={{
            app: 'dsb',
            community: slug,
            path: `${DSB_ROUTE.KANBAN}/ticket/${ticket.id}`,
          }}
          navigation='router'
          className={s.title}
        >
          {ticket.title}
        </PlatformLink>
      ) : (
        <CommunityPreviewLink
          href={`/${slug}/ticket/${ticket.innerId}`}
          className={s.title}
          previewId={String(ticket.innerId ?? ticket.id)}
        >
          {ticket.title}
        </CommunityPreviewLink>
      )}
      {ticket.digest && <p className={s.digest}>{ticket.digest}</p>}
      {ticket.plannedStartAt && ticket.plannedEndAt && (
        <p className={s.digest}>
          {t('ticket.card.planned_range', {
            start: ticket.plannedStartAt.slice(0, 10),
            end: ticket.plannedEndAt.slice(0, 10),
          })}
        </p>
      )}
      {participation.state === 'READY' && participation.participantsCount != null && (
        <div className={s.footer}>
          <Facepile
            size='small'
            users={(participation.previewUsers ?? []).map((user) => ({
              login: user.login,
              nickname: user.nickname ?? user.login,
              avatar: user.avatar ?? undefined,
            }))}
            total={participation.participantsCount}
            limit={6}
            showMore={false}
            cardMode='static'
          />
          <span>
            {t(
              participation.participantsCount === 1
                ? 'ticket.feedback.person'
                : 'ticket.feedback.people',
              {
                count: participation.participantsCount,
              },
            )}
          </span>
        </div>
      )}
      {participation.state === 'PENDING' && (
        <p role='status' className={s.feedbackState}>
          {t('ticket.feedback.pending')}
        </p>
      )}
      {ticket.feedbackSummary.participation.state === 'UNAVAILABLE' && (
        <button type='button' className={s.feedbackState} onClick={() => viewModel.retryFeedback()}>
          {t('ticket.feedback.retry')}
        </button>
      )}
      <div className={s.footer}>
        {CARD_STATS.map(({ key, label, Icon }) => {
          const description = t(label, { count: stats[key] })
          return (
            <span key={key} className={s.stat} title={description}>
              <Icon className={s.statIcon} aria-hidden />
              <span aria-hidden>{stats[key]}</span>
              <span className='sr-only'>{description}</span>
            </span>
          )
        })}
        <span className={s.source}>
          {t('ticket.card.source', { count: ticket.feedbackSummary.sourceCount })}
        </span>
      </div>
    </article>
  )
}

export default TicketCard
