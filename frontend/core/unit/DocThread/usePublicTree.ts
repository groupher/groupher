import { useQuery } from '@tanstack/react-query'

import { graphqlQueryOptions } from '~/query'
import type { TDocPublicTree, TDocPublicTreeQuery } from '~/spec'
import useAccount from '~/stores/account/hooks'
import useCommunity from '~/stores/community/hooks'

import { useDocCollection } from './collection'
import S from './schema'

const EMPTY_TREE: TDocPublicTree = {
  tabs: [],
}

/** Exposes public tree state and actions through the shared React hook boundary. */
export default function usePublicTree(initialTree?: TDocPublicTree | null): TDocPublicTree {
  const { slug: community } = useCommunity()
  const { selected } = useDocCollection()
  const collectionId = selected.id

  const { accountScope } = useAccount()
  const query = useQuery({
    ...graphqlQueryOptions<TDocPublicTreeQuery>(
      S.docPublicTree,
      { community, collectionId },
      accountScope ? { accountScope } : { publicOnly: true },
    ),
    staleTime: 0,
    gcTime: 0,
    refetchOnMount: 'always',
    retry: false,
  })
  if (query.isError) return EMPTY_TREE
  if (query.isPending) return initialTree ?? EMPTY_TREE
  return query.data?.docPublicTree ?? EMPTY_TREE
}
