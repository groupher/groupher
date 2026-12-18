import PlatformReviewBoundary from '@dash/components/PlatformReviewBoundary'
import Insights from '@dash/features/mcp-insights/Insights'
import { type ChangeSearch, validateInsightSearch } from '@dash/features/mcp-insights/search'
import { loadLocale } from '@dash/server/locale'
import { createFileRoute } from '@tanstack/react-router'

import LocaleStoreProvider from '~/stores/locale/provider'

export const Route = createFileRoute('/mcp-insights')({
  component: McpInsightsPage,
  validateSearch: validateInsightSearch,
  loaderDeps: ({ search }) => ({ lang: search.lang }),
  loader: ({ deps }) =>
    loadLocale({ data: { lang: deps.lang, routeOverride: Boolean(deps.lang) } }),
})

function McpInsightsPage() {
  const search = Route.useSearch()
  const locale = Route.useLoaderData()
  const navigate = Route.useNavigate()
  const changeSearch: ChangeSearch = (patch, replace) => {
    void navigate({ replace, search: (previous) => ({ ...previous, ...patch }) })
  }

  return (
    <LocaleStoreProvider initData={locale}>
      <PlatformReviewBoundary showNavigation={false}>
        <Insights search={search} changeSearch={changeSearch} />
      </PlatformReviewBoundary>
    </LocaleStoreProvider>
  )
}
