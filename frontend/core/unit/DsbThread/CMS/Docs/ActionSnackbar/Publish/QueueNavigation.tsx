import { useQuery } from '@tanstack/react-query'

import useTrans from '~/hooks/useTrans'
import { graphqlQueryOptions } from '~/query'
import useAccount from '~/stores/account/hooks'
import useCommunity from '~/stores/community/hooks'
import S from '~/unit/DsbThread/schema/docs'

import useCollectionId from '../../Editor/collection'
import type { TWorkspaceNode } from '../../Editor/SideTree/spec'
import NavigationSelection from './NavigationSelection'
import type { TPublishQueueController } from './usePublishQueue'

type Props = { queue: TPublishQueueController; blocked: boolean }

export default function QueueNavigation({ queue, blocked }: Props) {
  const { t } = useTrans()
  const { slug: community } = useCommunity()
  const collectionId = useCollectionId()
  const { accountScope } = useAccount()
  const { data, error, isFetching } = useQuery(
    graphqlQueryOptions<{
      docsWorkspaceTree?: { treeRevision: number; nodes: TWorkspaceNode[] }
    }>(S.docsWorkspaceTree, { community, collectionId }, { accountScope }),
  )
  const tree = data?.docsWorkspaceTree
  if (error) return <span>{t('dsb.doc.queue.unavailable')}</span>
  if (!tree || !queue.queue || !accountScope) return null

  return (
    <NavigationSelection
      key={JSON.stringify([
        accountScope,
        community,
        collectionId,
        tree.treeRevision,
        queue.queue.revision,
      ])}
      nodes={tree.nodes}
      queuedNodeIds={queue.queue.treeChanges.map((row) => row.nodeId)}
      blocked={blocked || isFetching}
      onEnqueue={(nodeIds) => void queue.enqueueNavigation(tree.treeRevision, nodeIds)}
    />
  )
}
