import { useQuery } from '@tanstack/react-query'
import { useMemo } from 'react'

import { browserGraphQLRequest } from '~/graphql/client'
import type { DocCoverQuery } from '~/graphql/generated/graphql'
import { graphqlQueryOptions } from '~/query'
import { executeCommand } from '~/query/mutation/optimistic/execute'
import type { TDocCoverLayout } from '~/spec'
import useAccount from '~/stores/account/hooks'
import useCommunity from '~/stores/community/hooks'
import useDsbShell from '~/stores/dsbShell/hooks'
import { DOC_COVER_VIEW } from '~/unit/DocCovers/constant'
import S from '~/unit/DocCovers/schema'
import type {
  TDocCoverPinnedDoc,
  TDocCovers,
  TDocCoverPinnedDocAppearance,
} from '~/unit/DocCovers/spec'
import { collectionCover } from '~/unit/DocThread/cover'

import DashboardSchema from '../../../schema/docs'
import { SIDE_TREE_NODE_TYPE } from '../Editor/SideTree/constant'
import { workspaceTabs } from '../Editor/SideTree/helper/workspace'
import type { TSideTreeGroup, TSideTreePage, TWorkspaceNode } from '../Editor/SideTree/spec'

type TRet = {
  community: string
  layout: TDocCoverLayout
  data: TDocCovers
  docs: readonly TCoverDocOption[]
  pinDoc: (nodeId: string) => Promise<void>
  unpinDoc: (nodeId: string) => Promise<void>
  reorderPinnedDocs: (docs: readonly TDocCoverPinnedDoc[]) => Promise<void>
  updateAppearance: (nodeId: string, appearance: TDocCoverPinnedDocAppearance) => Promise<void>
}

export type TCoverDocOption = {
  nodeId: string
  title: string
  path: string
  pinned: boolean
  disabled: boolean
  reason?: 'Not published'
}

const collectPages = (
  groups: readonly TSideTreeGroup[],
  ancestors: readonly string[],
): Array<{ page: TSideTreePage; path: string }> =>
  groups.flatMap((group) => {
    const path = [...ancestors, group.title].filter(Boolean)

    return group.pages.flatMap((child) =>
      child.type === SIDE_TREE_NODE_TYPE.GROUP
        ? collectPages([child], path)
        : child.type === SIDE_TREE_NODE_TYPE.PAGE
          ? [{ page: child, path: path.join(' / ') }]
          : [],
    )
  })

/**
 * Dashboard cover consumes the display-ready docCover query directly.
 */
export default function useLogic(collectionId: string, collectionSlug: string): TRet {
  const { slug: community } = useCommunity()
  const { accountScope } = useAccount()
  const dashboard = useDsbShell()
  const { data, refetch: reloadCover } = useQuery(
    graphqlQueryOptions<DocCoverQuery>(
      S.docCover,
      {
        community,
        collectionId,
        view: DOC_COVER_VIEW.DASHBOARD,
      },
      { accountScope },
    ),
  )
  const { data: treeData, refetch: reloadTree } = useQuery(
    graphqlQueryOptions<{ docsWorkspaceTree?: { nodes?: TWorkspaceNode[] } }>(
      DashboardSchema.docsWorkspaceTree,
      {
        community,
        collectionId,
      },
      { accountScope },
    ),
  )
  const coverData = useMemo(
    () => collectionCover(data?.docCover, collectionSlug),
    [data?.docCover, collectionSlug],
  )
  const docs = useMemo<TCoverDocOption[]>(
    () =>
      workspaceTabs(treeData?.docsWorkspaceTree?.nodes ?? []).flatMap((tab) =>
        collectPages(tab.groups, [tab.title]).map(({ page: doc, path }) => {
          const published = doc.publishState?.published === true

          return {
            nodeId: doc.id,
            title: doc.title || 'Untitled',
            path,
            pinned: coverData.pinnedDocs.some((pin) => pin.nodeId === doc.id),
            disabled: !published,
            reason: !published ? ('Not published' as const) : undefined,
          }
        }),
      ),
    [treeData, coverData.pinnedDocs],
  )

  const reload = (): void => {
    void reloadCover()
    void reloadTree()
  }

  const pinDoc = async (nodeId: string): Promise<void> => {
    await executeCommand({
      request: (variables) => browserGraphQLRequest(DashboardSchema.pinDocToCover, variables),
      variables: { community, collectionId, nodeId },
    })
    reload()
  }

  const unpinDoc = async (nodeId: string): Promise<void> => {
    await executeCommand({
      request: (variables) => browserGraphQLRequest(DashboardSchema.unpinDocFromCover, variables),
      variables: { community, collectionId, nodeId },
    })
    reload()
  }

  const reorderPinnedDocs = async (pinnedDocs: readonly TDocCoverPinnedDoc[]): Promise<void> => {
    await executeCommand({
      request: (variables) =>
        browserGraphQLRequest(DashboardSchema.reorderDocCoverPinnedDocs, variables),
      variables: { community, collectionId, nodeIds: pinnedDocs.map((doc) => doc.nodeId) },
    })
    void reloadCover()
  }

  const updateAppearance = async (
    nodeId: string,
    appearance: TDocCoverPinnedDocAppearance,
  ): Promise<void> => {
    await executeCommand({
      request: (variables) =>
        browserGraphQLRequest(DashboardSchema.updatePinnedDocAppearance, variables),
      variables: { community, collectionId, nodeId, appearance: JSON.stringify(appearance) },
    })
    void reloadCover()
  }

  return {
    community,
    layout: dashboard.docCoverLayout,
    data: coverData,
    docs,
    pinDoc,
    unpinDoc,
    reorderPinnedDocs,
    updateAppearance,
  }
}
