import PlatformReviewBoundary from '@dash/components/PlatformReviewBoundary'
import Insights from '@dash/features/mcp-insights/Insights'
import { type ChangeSearch, validateInsightSearch } from '@dash/features/mcp-insights/search'
import { createFileRoute } from '@tanstack/react-router'

export const Route = createFileRoute('/mcp-insights')({
  component: McpInsightsPage,
  validateSearch: validateInsightSearch,
})

function McpInsightsPage() {
  const search = Route.useSearch()
  const navigate = Route.useNavigate()
  const changeSearch: ChangeSearch = (patch, replace) => {
    void navigate({ replace, search: (previous) => ({ ...previous, ...patch }) })
  }

  return (
    <PlatformReviewBoundary showNavigation={false}>
      <Insights search={search} changeSearch={changeSearch} />
    </PlatformReviewBoundary>
  )
}
