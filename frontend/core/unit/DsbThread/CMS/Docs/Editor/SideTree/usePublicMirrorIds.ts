import { useQuery } from '@tanstack/react-query'
import { useMemo } from 'react'

import { graphqlQueryOptions } from '~/query'
import useAccount from '~/stores/account/hooks'
import useCommunity from '~/stores/community/hooks'
import S from '~/unit/DsbThread/schema/docs'

import useCollectionId from '../collection'
import { SIDE_TREE_NODE_TYPE } from './constant'
import type { TSideTreeGroup } from './spec'

const editableArticleIds = (groups: readonly TSideTreeGroup[]): string[] => {
  const ids = new Set<string>()
  const pending = [...groups]
  for (const group of pending) {
    for (const item of group.pages) {
      if (item.type === SIDE_TREE_NODE_TYPE.GROUP) pending.push(item)
      if (
        item.type === SIDE_TREE_NODE_TYPE.PAGE &&
        item.docId &&
        (item.workingCopyId || item.publishState?.published)
      ) {
        ids.add(item.docId)
      }
    }
  }
  return [...ids].sort()
}

/** Query the active tab once, including collapsed groups and published pages without a draft. */
export default function usePublicMirrorIds(groups: readonly TSideTreeGroup[]): ReadonlySet<string> {
  const { accountScope } = useAccount()
  const { slug: community } = useCommunity()
  const collectionId = useCollectionId()
  const articleIds = useMemo(() => editableArticleIds(groups), [groups])
  const enabled = !!accountScope && !!community && articleIds.length > 0
  const { data, isError } = useQuery({
    ...graphqlQueryOptions<{
      docsImpact?: { publicArticleIds: string[] } | null
    }>(S.docsImpact, { community, collectionId, articleIds }, { accountScope }),
    enabled,
    retry: false,
  })

  const publicIds = data?.docsImpact?.publicArticleIds
  return useMemo(() => {
    if (!enabled || isError || !publicIds) return new Set<string>()
    const selected = new Set(articleIds)
    return new Set(publicIds.filter((id) => selected.has(id)))
  }, [articleIds, enabled, isError, publicIds])
}
