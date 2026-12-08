import type { FeedbackState } from '~/graphql/generated/graphql'
import useTrans from '~/hooks/useTrans'

import useSalon from './salon'

type Props = {
  summary?: { state: FeedbackState; participantsCount: number | null }
  failed?: boolean
  open?: () => void
  retry: () => void
}

export default function ParticipationCount({ summary, failed, open, retry }: Props) {
  const { t } = useTrans()
  const s = useSalon()
  if (failed || summary?.state === 'UNAVAILABLE') {
    return (
      <button type='button' className={s.button} onClick={retry}>
        {t('ticket.feedback.retry')}
      </button>
    )
  }
  if (summary?.state !== 'READY' || summary.participantsCount == null) {
    return <span role='status'>{t('ticket.feedback.pending')}</span>
  }
  const label = t(
    summary.participantsCount === 1 ? 'ticket.feedback.person' : 'ticket.feedback.people',
    {
      count: summary.participantsCount,
    },
  )
  if (!open) return <span>{label}</span>
  return (
    <button type='button' className={s.button} onClick={open}>
      {label}
    </button>
  )
}
