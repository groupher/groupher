import { skipToken, useInfiniteQuery } from '@tanstack/react-query'

import { browserGraphQLRequest } from '~/graphql/client'
import useTrans from '~/hooks/useTrans'
import useAccount from '~/stores/account/hooks'
import Button from '~/ui/Buttons/Button'
import CopyButton from '~/ui/Buttons/CopyButton'

import { communityApiEvents, platformApiEvents } from './queries'
import useSalon from './salon/panel'
import type { TApiObservationDetail, TRecordType } from './spec'

export default function ApiRecordRelated({
  detail,
  community,
  onRecord,
  onRefresh,
}: {
  detail: TApiObservationDetail
  community?: string
  onRecord: (id: string, type: TRecordType) => void
  onRefresh: () => void
}) {
  const s = useSalon()
  const { t } = useTrans()
  const { accountScope } = useAccount()
  const page = detail.relatedDecisions
  const requestId = detail.record.requestId
  const filter = page
    ? {
        recordType: 'DECISIONS' as const,
        requestId: requestId ?? undefined,
        after: page.windowStart,
        before: page.windowEnd,
      }
    : undefined
  const more = useInfiniteQuery({
    queryKey: [
      'monitor',
      community,
      accountScope,
      'api',
      'related-decisions',
      filter,
      page?.snapshotToken,
    ],
    initialPageParam: page?.endCursor ?? undefined,
    queryFn:
      accountScope && filter && requestId
        ? async ({ pageParam }) =>
            community
              ? (
                  await browserGraphQLRequest(
                    communityApiEvents,
                    { community, filter, cursor: pageParam },
                    { accountScope },
                  )
                ).pagedCommunityApiEvents
              : (
                  await browserGraphQLRequest(
                    platformApiEvents,
                    { filter, cursor: pageParam },
                    { accountScope },
                  )
                ).pagedPlatformApiEvents
        : skipToken,
    getNextPageParam: (last) => (last?.hasNextPage ? (last.endCursor ?? undefined) : undefined),
    enabled: false,
  })
  const records = [
    ...(page?.entries ?? []),
    ...(more.data?.pages.flatMap((value) => value?.entries ?? []) ?? []),
  ]
  const hasNext = more.data?.pages.length ? more.data.pages.at(-1)?.hasNextPage : page?.hasNextPage
  return (
    <div className={s.related}>
      {detail.relatedRequest && (
        <div data-monitor-record-id={detail.relatedRequest.recordId}>
          <Button
            ghost
            noBorder
            width='w-full'
            className={s.row}
            onClick={() => onRecord(detail.relatedRequest!.recordId, 'REQUESTS')}
          >
            <span className={s.rowText}>
              {t('monitor.apiRequests')}{' '}
              <span>
                {detail.relatedRequest.status == null
                  ? t('monitor.unknown')
                  : `HTTP ${detail.relatedRequest.status}`}{' '}
                ›
              </span>
            </span>
          </Button>
        </div>
      )}
      {page && (
        <>
          <h3>
            {t('monitor.visibleDecisions')} · {page.total}
          </h3>
          <ul>
            {records.map((record) => (
              <li
                key={record.recordId}
                className={s.relatedRow}
                data-monitor-record-id={record.recordId}
              >
                <Button
                  ghost
                  noBorder
                  width='w-full'
                  className={s.relatedButton}
                  ariaLabel={`${record.action ?? record.stage ?? t('monitor.unknown')} · ${t('monitor.decisionId')} ${record.recordId} · ${record.result === 'allow' ? t('monitor.allowed') : record.result === 'deny' ? t('monitor.denied') : (record.result ?? t('monitor.unknown'))}`}
                  onClick={() => onRecord(record.recordId, 'DECISIONS')}
                >
                  <span className={s.rowText}>
                    <span className={s.relatedText}>
                      <span className={s.relatedAction}>
                        {record.action ?? record.stage ?? t('monitor.unknown')}
                      </span>
                      <span className={s.relatedId}>
                        {t('monitor.decisionId')} · {record.recordId}
                      </span>
                    </span>
                    <span className={s.relatedResult}>
                      {record.result === 'allow'
                        ? t('monitor.allowed')
                        : record.result === 'deny'
                          ? t('monitor.denied')
                          : (record.result ?? t('monitor.unknown'))}{' '}
                      ›
                    </span>
                  </span>
                </Button>
                <CopyButton
                  value={record.recordId}
                  label={`${t('ui.copy')} ${t('monitor.decisionId')} ${record.recordId}`}
                />
              </li>
            ))}
          </ul>
          {hasNext && (
            <Button
              ghost
              size='small'
              loading={more.isFetchingNextPage}
              disabled={!accountScope}
              onClick={() => void more.fetchNextPage()}
            >
              {t('logger.next')}
            </Button>
          )}
          {more.isError && (
            <Button ghost size='small' onClick={onRefresh}>
              {t('monitor.queryError')} · {t('monitor.retry')}
            </Button>
          )}
        </>
      )}
      {!detail.relatedRequest && !records.length && (
        <p className={s.muted}>{t('monitor.emptyRelated')}</p>
      )}
    </div>
  )
}
