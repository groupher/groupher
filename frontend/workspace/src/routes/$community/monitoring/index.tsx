import { createFileRoute } from '@tanstack/react-router'
import MonitoringLayout from '@workspace/features/monitor/MonitoringLayout'
import MonitoringOverview from '@workspace/features/monitor/MonitoringOverview'

import useCommunity from '~/stores/community/hooks'
import { validDay } from '~/unit/MonitorGroups/periods'

export const Route = createFileRoute('/$community/monitoring/')({
  validateSearch: (input: Record<string, unknown>) => ({ day: validDay(input.day) }),
  component: OverviewPage,
})

function OverviewPage() {
  const { community } = Route.useParams()
  const { day } = Route.useSearch()
  const { ref } = useCommunity()
  const navigate = Route.useNavigate()
  return (
    <MonitoringLayout community={community} source='overview'>
      <MonitoringOverview
        key={`${community}:${day ?? ''}`}
        community={community}
        communityRef={ref ?? ''}
        day={day}
        onDay={(day) =>
          void navigate({
            search: (previous) => ({ lang: previous.lang, mode: previous.mode, day }),
          })
        }
      />
    </MonitoringLayout>
  )
}
