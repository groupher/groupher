import { apiFindingSource } from './api-finding-source'
import ApiObservations from './ApiObservations'
import ApiRecordPanel from './ApiRecordPanel'
import FindingBrowser from './FindingBrowser'
import useSalon from './salon'
import type { ObservationSearch } from './search'
import SourceToolbar from './SourceToolbar'

export default function ApiMonitoring({
  community,
  search = {},
  onSearch,
}: {
  community?: string
  search?: ObservationSearch
  onSearch: (search: ObservationSearch, replace?: boolean) => void
}) {
  const s = useSalon()
  const view = search.view ?? 'findings'
  return (
    <section className={s.section}>
      <SourceToolbar
        view={view}
        onView={(view) =>
          onSearch({
            ...search,
            view,
            cursor: undefined,
            findingId: undefined,
            evidenceCursor: undefined,
            recordId: undefined,
            detailRecordType: undefined,
            recordTrail: undefined,
            requestId: undefined,
          })
        }
        hideRequestFilter
      />
      {view === 'records' ? (
        <ApiObservations embedded community={community} search={search} onSearch={onSearch} />
      ) : (
        <FindingBrowser
          source={apiFindingSource(community)}
          search={search}
          onSearch={onSearch}
          onRecord={(entry, next) =>
            onSearch({
              ...next,
              recordId: entry.recordId,
              recordType: entry.recordType,
              detailRecordType: entry.recordType,
              recordTab: 'overview',
              recordTrail: [],
            })
          }
          recordPanel={
            search.recordId && (
              <ApiRecordPanel community={community} search={search} onSearch={onSearch} />
            )
          }
        />
      )}
    </section>
  )
}
