import { createFileRoute, notFound } from '@tanstack/react-router'
import Layout from '@workspace/components/layouts/doc.import'

import DocsImport from '~/unit/DsbThread/CMS/Docs/Import'

export const Route = createFileRoute('/$community/doc/import')({
  validateSearch: (search: Record<string, unknown>) => {
    if (search.job !== undefined && (typeof search.job !== 'string' || !search.job)) {
      throw notFound()
    }
    return { job: search.job }
  },
  component: DocImportPage,
})

function DocImportPage() {
  const { docs } = Route.useRouteContext()
  const { job } = Route.useSearch()
  const navigate = Route.useNavigate()
  return (
    <Layout>
      <DocsImport
        collectionId={docs.collectionId}
        collections={docs.collections}
        jobId={job}
        onJobChange={(job) => navigate({ search: (previous) => ({ ...previous, job }) })}
      />
    </Layout>
  )
}
