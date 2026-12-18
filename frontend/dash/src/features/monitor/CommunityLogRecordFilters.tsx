import useCommunity from '~/stores/community/hooks'

import LogRecordFilters from './LogRecordFilters'
import type { ObservationSearch } from './search'

export default function CommunityLogRecordFilters({
  community,
  search,
  onSearch,
}: {
  community: string
  search: ObservationSearch
  onSearch: (search: ObservationSearch) => void
}) {
  const { ref } = useCommunity()
  return (
    <LogRecordFilters
      community={community}
      communityRef={ref ?? ''}
      search={search}
      onSearch={onSearch}
    />
  )
}
