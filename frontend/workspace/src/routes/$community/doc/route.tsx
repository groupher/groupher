import { Outlet, createFileRoute, notFound } from '@tanstack/react-router'
import DocCollectionSelect from '@workspace/components/DocCollectionSelect'
import Layout from '@workspace/components/layouts/doc'
import { loadDocCollections } from '@workspace/server/doc-collections'

export const Route = createFileRoute('/$community/doc')({
  validateSearch: (search: Record<string, unknown>) => {
    if (search.collection !== undefined && typeof search.collection !== 'string') throw notFound()
    return { collection: search.collection }
  },
  beforeLoad: async ({ params, search }) => {
    const docs = await loadDocCollections({
      data: { community: params.community, collection: search.collection },
    })
    if (!docs) throw notFound()
    return { docs }
  },
  component: DocPage,
})

function DocPage() {
  const { docs } = Route.useRouteContext()
  return (
    <Layout>
      <DocCollectionSelect key={`select-${docs.collectionId}`} {...docs} />
      <Outlet key={docs.collectionId} />
    </Layout>
  )
}
