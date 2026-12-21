import MonitoringLayout from '@dash/features/monitor/MonitoringLayout'
import { validateObservationSearch } from '@dash/features/monitor/search'
import SourceObservations from '@dash/features/monitor/SourceObservations'
import { communityMcpSource } from '@dash/features/monitor/sources'
import { GATE_ACTION } from '@groupher/contracts/gate'
import { createFileRoute } from '@tanstack/react-router'

export const Route = createFileRoute('/$community/monitoring/mcp')({
  validateSearch: (input) => validateObservationSearch(input) ?? {},
  component: McpPage,
})

function McpPage() {
  const { community } = Route.useParams()
  const search = Route.useSearch()
  const navigate = Route.useNavigate()
  return (
    <MonitoringLayout community={community} source='mcp' action={GATE_ACTION.MCP_COMMUNITY_READ}>
      <SourceObservations
        key={community}
        source={communityMcpSource(community)}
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
