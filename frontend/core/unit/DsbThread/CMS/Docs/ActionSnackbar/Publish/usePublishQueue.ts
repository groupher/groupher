import { useQuery } from '@tanstack/react-query'
import { useCallback, useEffect, useRef, useState } from 'react'

import { DSB_DOC_EVENT } from '~/const/dsb/docs'
import { browserGraphQLRequest, GraphQLRequestError } from '~/graphql/client'
import type {
  DocsImpactQuery,
  DocsMergeChoiceInput,
  DocsMergeField,
} from '~/graphql/generated/graphql'
import useEvent from '~/hooks/useEvent'
import useTrans from '~/hooks/useTrans'
import type {
  DocsQueueApprovalStatus,
  DocsQueueTreeChangeType,
} from '~/lib/graphql/generated/enums'
import { graphqlQueryOptions } from '~/query'
import { executeCommand } from '~/query/mutation/optimistic/execute'
import useAccount from '~/stores/account/hooks'
import useCommunity from '~/stores/community/hooks'
import { toast } from '~/ui/Toaster'
import S from '~/unit/DsbThread/schema/docs'

import useCollectionId from '../../Editor/collection'
import useDocsEditor from '../../Editor/store/hooks'

const navigationErrors = {
  docs_navigation_already_queued: 'dsb.doc.queue.navigation_already_queued',
  docs_navigation_parent_missing: 'dsb.doc.queue.navigation_parent_missing',
  docs_navigation_order_conflict: 'dsb.doc.queue.navigation_order_conflict',
  docs_navigation_target_missing: 'dsb.doc.queue.navigation_target_missing',
} as const

type TQueue = {
  revision: number
  approvalRequired: boolean
  allowSelfApproval: boolean
  approvalPolicyRevision: number
  approvalStatus: DocsQueueApprovalStatus | null
  articles: { articleId: string; workingCopyId: string; revision: number; title: string }[]
  treeChanges: { nodeId: string; changeType: DocsQueueTreeChangeType }[]
}

export type TDocsImpact = NonNullable<DocsImpactQuery['docsImpact']>

type TReleasePreview = {
  scope: string
  impact: TDocsImpact
  refreshed: boolean
}

type TDequeueConfirmation = { formatVersion: number; hash: string }
type TPendingDequeue = {
  articleId: string
  queueRevision: number
  confirmation: TDequeueConfirmation
}
type TMergeConflict = {
  articleId: string
  fields: DocsMergeField[]
  queueRevision: number
  defaultRevision: number
  workingCopyRevision: number
}

/** Reads and mutates the site's complete publication queue. */
export default function usePublishQueue() {
  const { t } = useTrans()
  const { slug: community } = useCommunity()
  const collectionId = useCollectionId()
  const { accountScope } = useAccount()
  const { docDraftInfo, publishView, reloadDocDraft, reloadSideTree, setPublishRuntime } =
    useDocsEditor()
  const [busy, setBusy] = useState(false)
  const [preview, setPreview] = useState<TReleasePreview | null>(null)
  const releasing = useRef(false)
  const [pendingDequeue, setPendingDequeue] = useState<TPendingDequeue | null>(null)
  const [mergeConflict, setMergeConflict] = useState<TMergeConflict | null>(null)
  const dirtyRef = useRef(publishView.isDirty || publishView.isSaving)
  dirtyRef.current = publishView.isDirty || publishView.isSaving
  const { data, error, refetch } = useQuery(
    graphqlQueryOptions<{ docsPublishQueue?: TQueue | null }>(
      S.docsPublishQueue,
      { community, collectionId },
      { accountScope },
    ),
  )
  const queue = data?.docsPublishQueue ?? null
  const count = queue ? queue.articles.length + queue.treeChanges.length : 0
  const enqueued = queue?.articles.some((article) => article.articleId === docDraftInfo.id) ?? false

  const releaseScope = JSON.stringify([accountScope, community, collectionId, queue?.revision])
  const canRelease =
    !!accountScope &&
    !!queue &&
    !!count &&
    !error &&
    !dirtyRef.current &&
    (!queue.approvalRequired || queue.approvalStatus === 'APPROVED')
  const currentScope = useRef<string | null>(null)
  currentScope.current = canRelease ? releaseScope : null
  const pendingRelease = preview?.scope === currentScope.current ? preview : null

  useEffect(() => {
    setPreview(null)
  }, [releaseScope, canRelease])

  const mergeDefault = useCallback(
    async (choices: DocsMergeChoiceInput[] = []) => {
      const member = queue?.articles.find((article) => article.articleId === docDraftInfo.id)
      if (
        !queue ||
        !member ||
        busy ||
        publishView.isDirty ||
        publishView.isSaving ||
        !docDraftInfo.workingCopyRevision
      )
        return
      const expected = choices.length ? mergeConflict : null
      if (
        choices.length &&
        (!expected ||
          expected.articleId !== member.articleId ||
          expected.queueRevision !== queue.revision ||
          expected.defaultRevision !== docDraftInfo.workingCopyRevision ||
          expected.workingCopyRevision !== member.revision)
      ) {
        setMergeConflict(null)
        await refetch()
        return
      }
      setBusy(true)
      try {
        const data = await executeCommand({
          request: (variables) => browserGraphQLRequest(S.mergeDocsQueueCopy, variables),
          variables: {
            community,
            collectionId,
            articleId: member.articleId,
            queueRevision: queue.revision,
            defaultRevision: docDraftInfo.workingCopyRevision,
            workingCopyRevision: member.revision,
            choices,
          },
        })
        const result = data?.mergeDocsQueueCopy
        if (!result) throw new Error('Unable to merge the draft')
        if (result.conflict) setMergeConflict({ articleId: member.articleId, ...result.conflict })
        else {
          setMergeConflict(null)
          await refetch()
        }
      } catch (err) {
        setMergeConflict(null)
        toast(err instanceof Error ? err.message : String(err), 'error')
        await refetch()
      } finally {
        setBusy(false)
      }
    },
    [
      busy,
      community,
      collectionId,
      docDraftInfo.id,
      docDraftInfo.workingCopyRevision,
      mergeConflict,
      publishView.isDirty,
      publishView.isSaving,
      queue,
      refetch,
    ],
  )

  useEffect(() => {
    setPublishRuntime?.({
      queueLoaded: queue !== null,
      publishCount: count,
      queueHasItems: count > 0,
      isPublishing: busy,
    })
  }, [busy, count, queue, setPublishRuntime])

  useEvent(
    DSB_DOC_EVENT.PUBLISH_QUEUE_RELOAD,
    () => {
      void refetch()
    },
    [refetch],
  )

  async function enqueueNavigation(treeRevision: number, nodeIds: string[]) {
    if (!accountScope || !queue || busy || error || dirtyRef.current || !nodeIds.length) return
    setBusy(true)
    try {
      await executeCommand({
        request: (variables) => browserGraphQLRequest(S.enqueueDocsNavigation, variables),
        variables: {
          community,
          collectionId,
          treeRevision,
          queueRevision: queue.revision,
          nodeIds,
        },
      })
    } catch (err) {
      const reason =
        err instanceof GraphQLRequestError ? err.errors[0]?.extensions?.reasonCode : undefined
      const key =
        typeof reason === 'string' && Object.hasOwn(navigationErrors, reason)
          ? navigationErrors[reason as keyof typeof navigationErrors]
          : 'dsb.doc.queue.navigation_failed'
      toast(t(key), 'error')
    } finally {
      await refetch()
      reloadSideTree?.()
      setBusy(false)
    }
  }

  const enqueue = useCallback(async () => {
    if (
      !queue ||
      busy ||
      enqueued ||
      publishView.isDirty ||
      publishView.isSaving ||
      !docDraftInfo.id ||
      !docDraftInfo.workingCopyRevision
    )
      return
    setBusy(true)
    try {
      await executeCommand({
        request: (variables) => browserGraphQLRequest(S.enqueueDocs, variables),
        variables: {
          community,
          collectionId,
          queueRevision: queue.revision,
          entries: [
            { articleId: docDraftInfo.id, defaultRevision: docDraftInfo.workingCopyRevision },
          ],
        },
      })
      await refetch()
    } catch (err) {
      toast(err instanceof Error ? err.message : String(err), 'error')
      await refetch()
    } finally {
      setBusy(false)
    }
  }, [
    busy,
    community,
    collectionId,
    docDraftInfo.id,
    docDraftInfo.workingCopyRevision,
    enqueued,
    publishView.isDirty,
    publishView.isSaving,
    queue,
    refetch,
  ])

  const readImpact = async () => {
    const data = await browserGraphQLRequest<DocsImpactQuery>(
      S.docsImpact,
      { community, collectionId },
      { accountScope: accountScope ?? undefined },
    )
    const impact = data?.docsImpact
    if (!impact || (impact.token !== null && typeof impact.token !== 'string')) {
      throw new Error('无法获取发布影响，请重新预览')
    }
    return impact
  }

  const publish = async (confirmed: TReleasePreview | null) => {
    if (!queue || busy || releasing.current || currentScope.current !== releaseScope) return
    if (confirmed && confirmed !== pendingRelease) return
    releasing.current = true
    setBusy(true)
    setPreview(null)
    try {
      const impact = confirmed?.impact ?? (await readImpact())
      if (currentScope.current !== releaseScope) return
      if (!confirmed && impact.token) {
        setPreview({ scope: releaseScope, impact, refreshed: false })
        return
      }

      try {
        await executeCommand({
          request: (variables) =>
            browserGraphQLRequest(S.releaseDocsQueue, variables, {
              accountScope: accountScope ?? undefined,
            }),
          variables: {
            community,
            collectionId,
            queueRevision: queue.revision,
            ...(impact.token ? { impactToken: impact.token } : {}),
          },
        })
      } catch (err) {
        // 只刷新读取结果，范围变化后必须再次由用户确认。
        await refetch()
        const changed =
          err instanceof GraphQLRequestError &&
          err.errors.some((error) => String(error.extensions?.code) === '4590')
        if (!changed || currentScope.current !== releaseScope) throw err
        const next = await readImpact()
        if (currentScope.current === releaseScope) {
          setPreview({ scope: releaseScope, impact: next, refreshed: true })
        }
        return
      }
      await refetch()
      reloadSideTree?.()
      if (!dirtyRef.current) reloadDocDraft?.()
    } catch (err) {
      toast(err instanceof Error ? err.message : String(err), 'error')
    } finally {
      releasing.current = false
      setBusy(false)
    }
  }

  const remove = useCallback(
    async (articleId: string, queueRevision: number, confirmation?: TDequeueConfirmation) => {
      await executeCommand({
        request: (variables) => browserGraphQLRequest(S.dequeueDocs, variables),
        variables: {
          community,
          collectionId,
          queueRevision,
          articleIds: [articleId],
          confirmation,
        },
      })
      setPendingDequeue(null)
      await refetch()
      reloadSideTree?.()
    },
    [community, collectionId, refetch, reloadSideTree],
  )

  const prepareDequeue = useCallback(
    async (articleId: string) => {
      if (!queue || busy) return
      setBusy(true)
      try {
        const data = await browserGraphQLRequest<{
          docsDequeuePreview?: {
            requiresConfirmation: boolean
            confirmation?: TDequeueConfirmation | null
          } | null
        }>(S.docsDequeuePreview, {
          community,
          collectionId,
          queueRevision: queue.revision,
          articleIds: [articleId],
        })
        const preview = data?.docsDequeuePreview
        if (!preview) throw new Error('Unable to check queue edits')
        if (preview.requiresConfirmation) {
          if (!preview.confirmation) throw new Error('Missing discard confirmation')
          setPendingDequeue({
            articleId,
            queueRevision: queue.revision,
            confirmation: preview.confirmation,
          })
        } else {
          await remove(articleId, queue.revision)
        }
      } catch (err) {
        toast(err instanceof Error ? err.message : String(err), 'error')
        await refetch()
      } finally {
        setBusy(false)
      }
    },
    [busy, community, collectionId, queue, refetch, remove],
  )

  const confirmDequeue = useCallback(async () => {
    if (!pendingDequeue || busy) return
    setBusy(true)
    try {
      await remove(
        pendingDequeue.articleId,
        pendingDequeue.queueRevision,
        pendingDequeue.confirmation,
      )
    } catch (err) {
      setPendingDequeue(null)
      toast(err instanceof Error ? err.message : String(err), 'error')
      await refetch()
    } finally {
      setBusy(false)
    }
  }, [busy, pendingDequeue, refetch, remove])

  return {
    queue,
    count,
    busy,
    enqueued,
    error,
    enqueue,
    enqueueNavigation,
    mergeDefault,
    mergeConflict,
    cancelMerge: () => setMergeConflict(null),
    release: () => publish(null),
    pendingRelease,
    confirmRelease: async () => {
      if (pendingRelease) await publish(pendingRelease)
    },
    cancelRelease: () => setPreview(null),
    refetch,
    pendingDequeue,
    prepareDequeue,
    confirmDequeue,
    cancelDequeue: () => setPendingDequeue(null),
  }
}

export type TPublishQueueController = ReturnType<typeof usePublishQueue>
