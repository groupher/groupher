import { docTreeClientQuery } from '@community/query/queries'
import { loadDocCollections, loadDocTree } from '@community/server/community'
import { Outlet, createFileRoute, notFound } from '@tanstack/react-router'

import ArticleStoreProvider from '~/stores/article/provider'
import { DocCollectionContext } from '~/unit/DocThread/collection'

export const Route = createFileRoute('/$community/doc')({
  validateSearch: (search: Record<string, unknown>): { collection?: string; node?: string } => {
    const { collection, node } = search
    if (collection !== undefined && (typeof collection !== 'string' || !collection))
      throw notFound()
    if (node !== undefined && (typeof node !== 'string' || !node || !collection)) throw notFound()
    return { collection, node }
  },
  beforeLoad: async ({ context, params, search }) => {
    const community = params.community
    const result = await loadDocCollections({ data: { community } })
    const collections = result?.collections ?? []
    const selected = collections.find((item) =>
      search.collection === undefined
        ? item.id === result?.defaultCollectionId
        : item.slug === search.collection,
    )
    if (!selected) throw notFound()

    const docPublicTree = context.requestContext.hasSession
      ? await loadDocTree({ data: { community, collectionId: selected.id } })
      : (await context.queryClient.fetchQuery(docTreeClientQuery(community, selected.id)))
          .docPublicTree
    return { docCollection: { selected, collections }, docPublicTree }
  },
  component: DocLayout,
})

function DocLayout() {
  const { docCollection } = Route.useRouteContext()
  return (
    <DocCollectionContext.Provider value={docCollection}>
      <ArticleStoreProvider
        key={docCollection.selected.id}
        initData={{ isFAQArticleLayout: false }}
      >
        <Outlet />
      </ArticleStoreProvider>
    </DocCollectionContext.Provider>
  )
}
