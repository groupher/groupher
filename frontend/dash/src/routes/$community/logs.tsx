import { createFileRoute } from '@tanstack/react-router'

import Logger from '~/unit/DsbThread/Logger'
import { validateLogSearch } from '~/unit/DsbThread/Logger/filters'

export const Route = createFileRoute('/$community/logs')({
  validateSearch: validateLogSearch,
  component: LogsPage,
})

function LogsPage() {
  const search = Route.useSearch()
  const { community } = Route.useParams()
  const navigate = Route.useNavigate()
  return (
    <Logger
      key={community}
      search={search}
      onSearch={(patch) => {
        void navigate({ replace: true, search: (prev) => ({ ...prev, ...patch }) })
      }}
      onCommunity={(slug) => {
        if (slug) void navigate({ params: { community: slug }, search: {} })
      }}
    />
  )
}
