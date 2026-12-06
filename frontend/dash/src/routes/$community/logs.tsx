import { createFileRoute } from '@tanstack/react-router'

import Logger from '~/unit/DsbThread/Logger'
import type { TLogSearch } from '~/unit/DsbThread/Logger/spec'

const keys: (keyof TLogSearch)[] = [
  'login',
  'level',
  'ticketId',
  'component',
  'httpRequestId',
  'operationRef',
  'jobId',
  'after',
  'before',
  'selectedAfter',
  'selectedBefore',
  'cursor',
]

export const Route = createFileRoute('/$community/logs')({
  validateSearch: (input: Record<string, unknown>): TLogSearch =>
    Object.fromEntries(
      keys.filter((key) => typeof input[key] === 'string').map((key) => [key, input[key]]),
    ),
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
        void navigate({ search: (prev) => ({ ...prev, ...patch }) })
      }}
      onCommunity={(slug) => {
        if (slug) void navigate({ params: { community: slug }, search: {} })
      }}
    />
  )
}
