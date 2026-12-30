import { GATE_ACTION as A, type TGateAction } from '@groupher/contracts/gate'
import { createServerFn } from '@tanstack/react-start'

import { granted } from '~/hooks/useGate/facts'
import { findFirstPage } from '~/unit/DsbThread/CMS/Docs/Editor/SideTree/helper/tree'
import { workspaceTabs } from '~/unit/DsbThread/CMS/Docs/Editor/SideTree/helper/workspace'
import type { TWorkspaceNode } from '~/unit/DsbThread/CMS/Docs/Editor/SideTree/spec'
import DashboardDocsSchema from '~/unit/DsbThread/schema/docs'

import { fetchGraphQL, getAuthToken, GraphQLRequestError, setPrivateCacheHeader } from './graphql'
import { checkWorkspaceAccess } from './workspace-access'

// CMS deliberately returns Community not-found when a caller cannot see the
// Admin-scoped resource, preventing membership enumeration.
const COMMUNITY_NOT_ACCESSIBLE_CODE = 5504

export type TDocEditorInitialData = {
  missingPreview?: boolean
  reviewOnly?: boolean
  accessDenied: boolean
  activeDocId: string | null
}

export const loadDocEditorData = createServerFn({ method: 'GET', strict: false })
  .validator((data: { community: string; collectionId?: string; docId: string | null }) => data)
  .handler(async ({ data }): Promise<TDocEditorInitialData> => {
    const token = getAuthToken()
    setPrivateCacheHeader()

    if (!token) {
      return {
        accessDenied: true,
        activeDocId: null,
      }
    }

    const { facts } = await checkWorkspaceAccess({
      community: data.community,
      section: 'doc/editor',
    })

    if (!data.collectionId) throw new Error('DOCS_COLLECTION_REQUIRED')

    const can = (action: TGateAction) =>
      granted(facts?.global, facts?.membership, action, {
        scope: 'community',
        community: data.community,
      })
    const approvalOnly =
      can(A.DOC_QUEUE_APPROVE) && !can(A.DOC_QUEUE_WRITE) && !can(A.DOC_QUEUE_PUBLISH)
    const reviewer = can(A.DOC_QUEUE_PREVIEW) && can(A.DOC_QUEUE_APPROVE)
    const review = { reviewOnly: true, accessDenied: false, activeDocId: null }
    if (approvalOnly) {
      if (reviewer) return review
      return { missingPreview: true, accessDenied: true, activeDocId: null }
    }

    const treeResult = await fetchGraphQL(
      DashboardDocsSchema.docsWorkspaceTree,
      { community: data.community, collectionId: data.collectionId },
      token,
    ).catch((error: unknown) => {
      if (
        error instanceof GraphQLRequestError &&
        error.backendCode === COMMUNITY_NOT_ACCESSIBLE_CODE
      ) {
        return null
      }

      throw error
    })

    if (!treeResult) {
      if (reviewer) return review
      return {
        accessDenied: true,
        activeDocId: null,
      }
    }
    const nodes = (treeResult.data?.docsWorkspaceTree?.nodes ?? []) as TWorkspaceNode[]
    const requested = nodes.find((node) => node.type === 'PAGE' && node.docId === data.docId)
    if (data.docId !== null && !requested) throw new Error('DOCS_PAGE_NOT_FOUND')

    const first = workspaceTabs(nodes)
      .map((tab) => findFirstPage(tab.groups))
      .find(Boolean)
    const activeDocId = requested?.docId ?? (first && 'docId' in first ? first.docId : null) ?? null

    return {
      accessDenied: false,
      activeDocId,
    }
  })
