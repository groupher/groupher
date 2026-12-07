import useTrans from '~/hooks/useTrans'
import type { TTicket } from '~/spec'

import useSalon from './salon'

type Props = {
  summary: TTicket['feedbackSummary']
  retry: () => void
}

export default function Summary({ summary, retry }: Props) {
  const { t } = useTrans()
  const s = useSalon()
  const { participation } = summary
  return (
    <div className={s.stats}>
      <span>{t('ticket.stats.upvotes', { count: summary.upvotesCount })}</span>
      <span>{t('ticket.stats.comments', { count: summary.commentsCount })}</span>
      <span>{t('ticket.stats.views', { count: summary.views })}</span>
      <span>{t('ticket.card.source', { count: summary.sourceCount })}</span>
      {participation.state === 'READY' && participation.participantsCount != null ? (
        <span>
          {t(
            participation.participantsCount === 1
              ? 'ticket.feedback.person'
              : 'ticket.feedback.people',
            { count: participation.participantsCount },
          )}
        </span>
      ) : participation.state === 'PENDING' ? (
        <span role='status'>{t('ticket.feedback.pending')}</span>
      ) : (
        <button type='button' className={s.button} onClick={retry}>
          {t('ticket.feedback.retry')}
        </button>
      )}
    </div>
  )
}
