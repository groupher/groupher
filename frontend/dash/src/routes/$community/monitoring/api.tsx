import ApiMonitoring from '@dash/features/monitor/ApiMonitoring'
import MonitoringLayout from '@dash/features/monitor/MonitoringLayout'
import { validateObservationSearch } from '@dash/features/monitor/search'
import { GATE_ACTION } from '@groupher/contracts/gate'
import { createFileRoute } from '@tanstack/react-router'

export const Route = createFileRoute('/$community/monitoring/api')({
  validateSearch: (input) => validateObservationSearch(input, 'api') ?? {},
  component: ApiPage,
})

function ApiPage() {
  const { community } = Route.useParams()
  const search = Route.useSearch()
  const navigate = Route.useNavigate()
  return (
    <MonitoringLayout community={community} source='api' action={GATE_ACTION.API_MONITOR_READ}>
      <ApiMonitoring
        key={community}
        community={community}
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
