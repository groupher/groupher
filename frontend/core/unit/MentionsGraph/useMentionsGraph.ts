import { useInfiniteQuery, useQueryClient } from '@tanstack/react-query'
import { useEffect, useMemo } from 'react'

import { MENTIONS_GRAPH_CONTENT_CHANGE } from '~/graphql/client'
import type { PagedMentionsGraphQuery } from '~/lib/graphql/generated/graphql'
import { mentionsGraphQueries, type MentionsGraphFocus } from '~/query/mentionsGraph'
import useAccount from '~/stores/account/hooks'

type Node = PagedMentionsGraphQuery['mentionsGraph']['nodes'][number]
type Edge = PagedMentionsGraphQuery['mentionsGraph']['edges'][number]

/** Revalidates visible pages for the current account and drops stale results after access changes. */
export default function useMentionsGraph(community: string, focus: MentionsGraphFocus) {
  const client = useQueryClient()
  const { accountScope } = useAccount()
  const options = mentionsGraphQueries.page(accountScope, community, focus)
  const query = useInfiniteQuery(options)
  const verified = query.isFetchedAfterMount && !query.isRefetching && !query.isError

  useEffect(() => {
    const refresh = () => {
      void client.resetQueries({ queryKey: options.queryKey, exact: true })
    }
    window.addEventListener(MENTIONS_GRAPH_CONTENT_CHANGE, refresh)
    return () => window.removeEventListener(MENTIONS_GRAPH_CONTENT_CHANGE, refresh)
  }, [client, accountScope, community, focus])

  const graph = useMemo(() => {
    const nodesById = new Map<string, Node>()
    const edgesById = new Map<string, Edge>()

    if (verified) {
      query.data?.pages.forEach((page) => {
        page.nodes.forEach((node) => nodesById.set(node.id, node))
        page.edges.forEach((edge) => edgesById.set(edge.id, edge))
      })
    }

    return {
      nodes: [...nodesById.values()],
      edges: [...edgesById.values()],
      hasNextPage: verified && query.hasNextPage,
    }
  }, [query.data, query.hasNextPage, verified])

  return {
    ...graph,
    loading: !verified && !query.isError,
    failed: query.isError,
    retry: () => client.resetQueries({ queryKey: options.queryKey, exact: true }),
    loadMore: () => query.fetchNextPage(),
    loadingMore: query.isFetchingNextPage,
  }
}
