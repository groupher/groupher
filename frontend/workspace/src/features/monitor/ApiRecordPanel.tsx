import { skipToken, useQuery } from '@tanstack/react-query'
import { useRef } from 'react'

import { browserGraphQLRequest } from '~/graphql/client'
import useTrans from '~/hooks/useTrans'
import useAccount from '~/stores/account/hooks'
import Button from '~/ui/Buttons/Button'

import ApiRecordOverview from './ApiRecordOverview'
import ApiRecordRelated from './ApiRecordRelated'
import ObservationPanel from './ObservationPanel'
import { communityApiObservation, platformApiObservation } from './queries'
import RecordTabs from './RecordTabs'
import useSalon from './salon/panel'
import type { ObservationSearch } from './search'
import type { TRecordType } from './spec'

export default function ApiRecordPanel({
  community,
  search,
  onSearch,
}: {
  community?: string
  search: ObservationSearch
  onSearch: (search: ObservationSearch) => void
}) {
  const s = useSalon()
  const content = useRef<HTMLDivElement>(null)
  const { t } = useTrans()
  const { accountScope } = useAccount()
  const recordId = search.recordId!
  const recordType = search.detailRecordType ?? search.recordType ?? 'REQUESTS'
  const trail = search.recordTrail ?? []
  const navigation = useRef({
    key: `${recordType}:${recordId}`,
    trail,
    returned: undefined as (typeof trail)[number] | undefined,
  })
  const key = `${recordType}:${recordId}`
  if (navigation.current.key !== key) {
    const parent = navigation.current.trail.at(-1)
    navigation.current = {
      key,
      trail,
      returned: parent?.id === recordId && parent.type === recordType ? parent : undefined,
    }
  } else navigation.current.trail = trail
  const returned = navigation.current.returned
  const tab = search.recordTab ?? 'overview'
  const query = useQuery({
    queryKey: ['monitor', community, accountScope, 'api', 'record', recordType, recordId],
    queryFn: accountScope
      ? async () => {
          const variables = { recordType, recordId }
          const context = { accountScope }
          return community
            ? (
                await browserGraphQLRequest(
                  communityApiObservation,
                  { community, ...variables },
                  context,
                )
              ).communityApiObservation
            : (await browserGraphQLRequest(platformApiObservation, variables, context))
                .platformApiObservation
        }
      : skipToken,
  })
  const open = (id: string, type: TRecordType) =>
    onSearch({
      ...search,
      recordId: id,
      detailRecordType: type,
      recordTab: 'overview',
      recordScroll: 0,
      recordFocusId: undefined,
      recordTrail: [
        ...trail,
        {
          id: recordId,
          type: recordType,
          scroll: content.current?.closest('[data-drawer-scroll-container]')?.scrollTop ?? 0,
          tab,
          focusId: id,
        },
      ].slice(-8),
    })
  const back = trail.length
    ? () => {
        const previous = trail.at(-1)!
        onSearch({
          ...search,
          recordId: previous.id,
          detailRecordType: previous.type,
          recordTab: previous.tab ?? 'related',
          recordScroll: previous.scroll,
          recordFocusId: previous.focusId,
          recordTrail: trail.slice(0, -1),
        })
      }
    : search.findingId
      ? () =>
          onSearch({
            ...search,
            recordId: undefined,
            detailRecordType: undefined,
            recordTrail: undefined,
          })
      : undefined
  return (
    <ObservationPanel
      title={t(recordType === 'REQUESTS' ? 'monitor.apiRequests' : 'monitor.apiDecisions')}
      onBack={back}
      navigationKey={`${recordType}:${recordId}:${Boolean(query.data)}`}
      openerId={
        search.findingId ? `finding:${search.findingId}` : `record:${trail[0]?.id ?? recordId}`
      }
      initialScroll={search.recordScroll ?? returned?.scroll}
      focusRecord={search.recordFocusId ?? returned?.focusId}
      onClose={() =>
        onSearch({
          ...search,
          findingId: undefined,
          evidenceCursor: undefined,
          recordId: undefined,
          detailRecordType: undefined,
          recordTrail: undefined,
          recordTab: undefined,
          evidenceScroll: undefined,
          returnRecordId: undefined,
        })
      }
    >
      <div ref={content} className={s.content}>
        <RecordTabs
          value={tab}
          onChange={(recordTab) =>
            onSearch({
              ...search,
              recordTab: recordTab === 'raw' || recordTab === 'related' ? recordTab : 'overview',
            })
          }
        />
        {query.isPending && <p>{t('logger.loading')}</p>}
        {query.isError && (
          <Button ghost onClick={() => void query.refetch()}>
            {t('monitor.queryError')} · {t('monitor.retry')}
          </Button>
        )}
        {query.isSuccess && !query.data && <p>{t('logger.invisible')}</p>}
        {query.data && (
          <>
            {tab === 'overview' && (
              <>
                <ApiRecordOverview record={query.data.record} />
                <ApiRecordRelated
                  detail={query.data}
                  community={community}
                  onRecord={open}
                  onRefresh={() => void query.refetch()}
                />
              </>
            )}
            {tab === 'raw' && (
              <pre className={s.raw}>{JSON.stringify(query.data.record, null, 2)}</pre>
            )}
            {tab === 'related' && (
              <ApiRecordRelated
                detail={query.data}
                community={community}
                onRecord={open}
                onRefresh={() => void query.refetch()}
              />
            )}
          </>
        )}
      </div>
    </ObservationPanel>
  )
}
