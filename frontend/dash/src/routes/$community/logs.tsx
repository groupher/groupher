import { createFileRoute, Link } from '@tanstack/react-router'

import useTrans from '~/hooks/useTrans'
import Logger from '~/unit/DsbThread/Logger'
import { validateLogSearch } from '~/unit/DsbThread/Logger/filters'
import Findings from '~/unit/DsbThread/Logger/Findings'
import validateFindingsSearch from '~/unit/DsbThread/Logger/Findings/validateSearch'

export const Route = createFileRoute('/$community/logs')({
  validateSearch: (input: Record<string, unknown>) => ({
    ...validateLogSearch(input),
    ...validateFindingsSearch(input),
  }),
  component: LogsPage,
})

function LogsPage() {
  const { t } = useTrans()
  const search = Route.useSearch()
  const { community } = Route.useParams()
  const navigate = Route.useNavigate()
  const view = search.view ?? 'findings'
  const onSearch = (patch: Partial<typeof search>) => {
    void navigate({ replace: true, search: (prev) => ({ ...prev, ...patch }) })
  }
  return (
    <>
      <nav
        className='flex gap-5 border-b border-neutral-200 px-6 py-3 text-sm dark:border-neutral-800'
        aria-label={t('logger.logs')}
      >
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
      </nav>
      {view === 'findings' ? (
        <Findings key={community} search={search} onSearch={onSearch} />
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
