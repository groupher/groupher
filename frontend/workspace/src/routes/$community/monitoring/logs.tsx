import { GATE_ACTION } from '@groupher/contracts/gate'
import { createFileRoute } from '@tanstack/react-router'
import MonitoringLayout from '@workspace/features/monitor/MonitoringLayout'
import { validateObservationSearch } from '@workspace/features/monitor/search'
import SourceObservations from '@workspace/features/monitor/SourceObservations'
import { communityLogSource } from '@workspace/features/monitor/sources'

export const Route = createFileRoute('/$community/monitoring/logs')({
  validateSearch: (input) => validateObservationSearch(input) ?? {},
  component: LogsPage,
})

function LogsPage() {
  const { community } = Route.useParams()
  const search = Route.useSearch()
  const navigate = Route.useNavigate()
  return (
    <MonitoringLayout community={community} source='logs' action={GATE_ACTION.LOGGER_READ}>
      <SourceObservations
        key={community}
        source={communityLogSource(community)}
        search={search}
        onSearch={(value, replace) =>
          void navigate({
            replace,
            search: (previous) => ({ lang: previous.lang, mode: previous.mode, ...value }),
          })
        }
      />
    </MonitoringLayout>
  )
}
