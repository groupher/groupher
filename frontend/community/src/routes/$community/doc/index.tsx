import { loadDocNode } from '@community/server/community'
import { communityPublicPath } from '@community/server/public-path'
import { createFileRoute, notFound, redirect } from '@tanstack/react-router'

import DocThread from '~/unit/DocThread'
import { collectionHref, publicPagePath } from '~/unit/DocThread/helper'

export const Route = createFileRoute('/$community/doc/')({
  loaderDeps: ({ search }) => ({ node: search.node, collection: search.collection }),
  loader: async ({ context, params, deps, location }) => {
    if (!deps.node) return
    if (!context.docPublicTree || !deps.collection) throw notFound()
    const page = await loadDocNode({
      data: {
        community: params.community,
        collectionId: context.docCollection.selected.id,
        nodeId: deps.node,
      },
    })
    const suffix = publicPagePath(page, params.community, deps.node)
    if (!suffix) throw notFound()
    const path = communityPublicPath(params.community, suffix, context.requestContext.customDomain)
    const href = collectionHref(path, deps.collection)
    const direct = page?.unlisted ? `${href}&node=${encodeURIComponent(deps.node)}` : href
    throw redirect({ href: location.hash ? `${direct}#${location.hash}` : direct, replace: true })
  },
  head: ({ params, matches, match }) => ({
    links: [
      {
        rel: 'canonical',
        href: collectionHref(
          communityPublicPath(params.community, '/doc', matches),
          match.search.collection,
        ),
      },
    ],
  }),
  component: () => <DocThread />,
})
