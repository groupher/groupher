import RestrictedResource from '@community/components/RestrictedResource'
import { communityQueries } from '@community/query/queries'
import { loadResourceWithStatus } from '@community/query/restrictedResource'
import { loadDoc, loadDocNode } from '@community/server/community'
import { communityPublicPath } from '@community/server/public-path'
import { createFileRoute, notFound } from '@tanstack/react-router'
import { useSyncExternalStore } from 'react'

import { THREAD } from '~/const/thread'
import ArticleQueryProvider from '~/query/ArticleQueryProvider'
import useAccount from '~/stores/account/hooks'
import ArticleFooter from '~/unit/ArticleView/ArticleFooter'
import PostSubscription from '~/unit/CommunitySubscription/PostSubscription'
import DocThread from '~/unit/DocThread'
import { collectionHref, hasDoc, publicPagePath } from '~/unit/DocThread/helper'

export const Route = createFileRoute('/$community/doc/$id/$slug')({
  loaderDeps: ({ search }) => ({ node: search.node, collection: search.collection }),
  loader: async ({ context, params, deps }) => {
    const { resource: doc, restricted } = await loadResourceWithStatus(
      () =>
        context.requestContext.hasSession
          ? loadDoc({ data: { community: params.community, innerId: params.id } })
          : context.queryClient.fetchQuery({
              ...communityQueries.doc(params.community, params.id),
              staleTime: 0,
            }),
      params.community,
      { type: 'DOC', articleInnerId: params.id },
    )
    if (restricted) return { doc: null, restricted }
    if (!doc) throw notFound()
    if (deps.node) {
      const page = await loadDocNode({
        data: {
          community: params.community,
          collectionId: context.docCollection.selected.id,
          nodeId: deps.node,
        },
      })
      const path = publicPagePath(page, params.community, deps.node)
      if (!path || page?.docId !== doc.id || path !== `/doc/${params.id}/${params.slug}`)
        throw notFound()
    } else if (context.docPublicTree && (!doc.id || !hasDoc(context.docPublicTree, doc.id))) {
      throw notFound()
    }
    await context.queryClient.ensureQueryData(
      communityQueries.stat(context.queryClient, params.community, THREAD.DOC, params.id),
    )
    return { doc, restricted: null }
  },
  head: ({ loaderData, params, matches, match }) => ({
    meta:
      loaderData?.doc?.title || loaderData?.restricted?.title
        ? [{ title: loaderData.doc?.title || loaderData.restricted?.title || '' }]
        : [],
    links: [
      {
        rel: 'canonical',
        href: detailCanonical(
          communityPublicPath(params.community, `/doc/${params.id}/${params.slug}`, matches),
          match.search.collection,
          loaderData?.doc ? match.search.node : undefined,
        ),
      },
    ],
  }),
  component: DocArticle,
})

// 未列出页面只能通过已授权的节点直达，canonical 必须保留该定位。
function detailCanonical(path: string, collection?: string, node?: string) {
  const href = collectionHref(path, collection)
  return collection && node ? `${href}&node=${encodeURIComponent(node)}` : href
}

const subscribeHydration = () => () => {}

function DocArticle() {
  const { doc, restricted } = Route.useLoaderData()
  const { docPublicTree } = Route.useRouteContext()
  const hydrated = useSyncExternalStore(
    subscribeHydration,
    () => true,
    () => false,
  )
  const { community, id } = Route.useParams()
  const { accountScope } = useAccount()
  if (restricted) {
    return <RestrictedResource node={restricted} />
  }
  return (
    <ArticleQueryProvider
      initialArticle={hydrated ? undefined : doc}
      accountScope={accountScope ?? undefined}
      community={community}
      innerId={id}
      thread={THREAD.DOC}
    >
      <>
        <DocThread
          article
          initialTree={hydrated ? undefined : docPublicTree}
          community={community}
          innerId={Number(id)}
        />
        <PostSubscription thread='DOC' innerId={Number(id)} />
        <ArticleFooter />
      </>
    </ArticleQueryProvider>
  )
}
