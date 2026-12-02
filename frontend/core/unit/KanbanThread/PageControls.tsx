import type { TKanbanPage } from '~/hooks/useKanbanTickets'
import useTrans from '~/hooks/useTrans'
import { isInternalTicketPageDenied } from '~/query/ticket'
import Pagi from '~/ui/Pagi'
import CursorPagination from '~/ui/Pagi/CursorPagination'

/** Each board owns its continuation and retry independently of adjacent boards. */
export default function PageControls({ page }: { page: TKanbanPage }) {
  const { t } = useTrans()
  if (isInternalTicketPageDenied(page.error))
    return <p role='alert'>{t('ticket.internal.denied')}</p>
  if (page.error)
    return (
      <div role='alert'>
        {t('ticket.management.failed')}
        <button type='button' onClick={page.retry}>
          重试
        </button>
      </div>
    )
  if (page.pageInfo?.__typename === 'OffsetPageInfo' && page.mode === 'PAGE')
    return <Pagi pageInfo={page.pageInfo} onChange={page.setPage} />
  return (
    <CursorPagination
      mode={page.mode}
      hasNextPage={!!page.pageInfo?.hasNextPage}
      isLoading={page.pending}
      onLoadMore={page.next}
      onRetry={page.retry}
      error={null}
    />
  )
}
