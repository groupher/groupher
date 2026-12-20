import { GATE_ACTION } from '@groupher/contracts/gate'
import { createFileRoute } from '@tanstack/react-router'
import MonitoringLayout from '@workspace/features/monitor/MonitoringLayout'
import { validateObservationSearch } from '@workspace/features/monitor/search'
import SourceObservations from '@workspace/features/monitor/SourceObservations'
import { communityMcpSource } from '@workspace/features/monitor/sources'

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
