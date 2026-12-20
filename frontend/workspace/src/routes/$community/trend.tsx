import { createFileRoute } from '@tanstack/react-router'
import TrendRoutePage from '@workspace/components/TrendRoutePage'
import { loadTrendOverview } from '@workspace/server/trend'

export const Route = createFileRoute('/$community/trend')({
  staleTime: 60_000,
  loader: ({ params }) => loadTrendOverview({ data: { community: params.community } }),
  component: TrendPage,
})

function TrendPage() {
  return <TrendRoutePage overview={Route.useLoaderData()} />
}
