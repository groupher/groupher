import ApiObservations from '@dash/features/observer/ApiObservations'
import { validateObservationSearch } from '@dash/features/observer/search'
import SourceObservations from '@dash/features/observer/SourceObservations'
import { communityMcpSource } from '@dash/features/observer/sources'
import { GATE_ACTION } from '@groupher/contracts/gate'
import { createFileRoute, Link } from '@tanstack/react-router'

import useGate from '~/hooks/useGate'
import useTrans from '~/hooks/useTrans'
import useCommunity from '~/stores/community/hooks'
import Logger from '~/unit/DsbThread/Logger'
import { validateLogSearch } from '~/unit/DsbThread/Logger/filters'
import Findings from '~/unit/DsbThread/Logger/Findings'
import validateFindingsSearch from '~/unit/DsbThread/Logger/Findings/validateSearch'

export const Route = createFileRoute('/$community/logs')({
  validateSearch: (input: Record<string, unknown>) => ({
    ...validateLogSearch(input),
    ...validateFindingsSearch(input),
    observation: validateObservationSearch(input.observation),
  }),
  component: LogsPage,
})

function LogsPage() {
  const { t } = useTrans()
  const search = Route.useSearch()
  const { community } = Route.useParams()
  const navigate = Route.useNavigate()
  const { ref } = useCommunity()
  const gate = useGate({ community: { slug: community, ref: ref ?? '' } })
  const target = { scope: 'community' as const, community }
  const canReadMcp = gate.can(GATE_ACTION.MCP_COMMUNITY_READ, target)
  const canReadApi = gate.can(GATE_ACTION.API_OBSERVER_READ, target)
  const canReadLogs = gate.can(GATE_ACTION.LOGGER_READ, target)
  const view =
    search.view ?? (canReadLogs ? 'findings' : canReadMcp ? 'mcp' : canReadApi ? 'api' : 'findings')
  const onSearch = (patch: Partial<typeof search>) => {
    void navigate({ replace: true, search: (prev) => ({ ...prev, ...patch }) })
  }
  return (
    <>
      <nav
        className='flex gap-5 border-b border-neutral-200 px-6 py-3 text-sm dark:border-neutral-800'
        aria-label={t('logger.logs')}
      >
        {canReadLogs && (
          <>
            <Link
              from={Route.fullPath}
              to={Route.fullPath}
              search={(prev) => ({ ...prev, view: 'findings' })}
              aria-current={view === 'findings' ? 'page' : undefined}
              className={view === 'findings' ? 'font-semibold' : 'text-neutral-500'}
            >
              {t('logger.findings')}
            </Link>
            <Link
              from={Route.fullPath}
              to={Route.fullPath}
              search={(prev) => ({ ...prev, view: 'events' })}
              aria-current={view === 'events' ? 'page' : undefined}
              className={view === 'events' ? 'font-semibold' : 'text-neutral-500'}
            >
              {t('logger.events')}
            </Link>
          </>
        )}
        {canReadMcp && (
          <Link
            from={Route.fullPath}
            to={Route.fullPath}
            search={(prev) => ({ ...prev, view: 'mcp' })}
            aria-current={view === 'mcp' ? 'page' : undefined}
          >
            MCP
          </Link>
        )}
        {canReadApi && (
          <Link
            from={Route.fullPath}
            to={Route.fullPath}
            search={(prev) => ({ ...prev, view: 'api' })}
            aria-current={view === 'api' ? 'page' : undefined}
          >
            API
          </Link>
        )}
      </nav>
      {view === 'findings' ? (
        <Findings key={community} search={search} onSearch={onSearch} />
      ) : view === 'mcp' ? (
        canReadMcp && (
          <SourceObservations
            source={communityMcpSource(community)}
            key={community}
            search={search.observation}
            onSearch={(observation, replace) =>
              void navigate({ replace, search: (prev) => ({ ...prev, observation }) })
            }
          />
        )
      ) : view === 'api' ? (
        canReadApi && <ApiObservations community={community} key={community} />
      ) : (
        <Logger
          key={community}
          search={search}
          onSearch={onSearch}
          onCommunity={(slug) => {
            if (slug) void navigate({ params: { community: slug }, search: { view: 'events' } })
          }}
        />
      )}
    </>
  )
}
