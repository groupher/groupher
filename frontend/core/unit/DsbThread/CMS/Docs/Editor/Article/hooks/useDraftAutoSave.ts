import { useCallback, useEffect, useLayoutEffect, useRef } from 'react'

import { ARTICLE_STAGE } from '~/const/article'
import { browserGraphQLRequest } from '~/graphql/client'
import { saveDocWorkingCopy, type TSaveDocWorkingCopyInput } from '~/lib/artimentPublisher'
import { ContentPublishError, isRejectedContentPayload } from '~/lib/contentPublisher'
import { slugify } from '~/lib/slug'
import {
  createCmdIntent,
  isCmdIntentRetryable,
  recoverAccountIntents,
  sendCmdIntent,
} from '~/query/mutation/cmdIntent'
import { createCommandHandle, executeCommand } from '~/query/mutation/optimistic/execute'
import useAccount from '~/stores/account/hooks'
import useCommunity from '~/stores/community/hooks'
import { toast } from '~/ui/Toaster'
import S from '~/unit/DsbThread/schema/docs'

import useCollectionId from '../../collection'
import useDocsEditorCommands from '../../commands/hooks'
import { reloadDocsPublishQueue } from '../../helper'
import type { TSideTreeChild } from '../../SideTree/spec'
import { DOC_AUTO_SAVE_DELAY } from '../constant'
import {
  composeDraftPublishState,
  composeDraftSaveInput,
  composeEditorDraft,
  composeEditorDraftMeta,
  composeWorkingCopySession,
} from '../helper'
import type { TDocEditorSource, TDocWorkingCopy } from '../spec'
import type { TDraftEditorState } from './useDraftEditorState'

type TParams = {
  patchSideTreeChild: (childId: string, patch: Partial<TSideTreeChild>) => void
}

const DOC_SAVE_WORKING_COPY_OPERATION = 'doc.save_working_copy'
const CMD_INTENT_STORAGE_UNAVAILABLE =
  'Local save failed: this draft could not be recorded, so the server was not contacted. Your edits are preserved.'

/** Exposes draft auto save state and actions through the shared React hook boundary. */
export default function useDraftAutoSave(
  draftState: TDraftEditorState,
  { patchSideTreeChild }: TParams,
) {
  const { slug: community } = useCommunity()
  const collectionId = useCollectionId()
  const { accountScope } = useAccount()
  const { registerSaveDocDraft } = useDocsEditorCommands()
  const failedAutoSaveDraftRef = useRef<TDraftEditorState['draft'] | null>(null)
  const pendingSaveRef = useRef<{
    startedDraft: TDraftEditorState['draft']
    unknown: boolean
    tracked: boolean
    requestDraft: ReturnType<typeof composeEditorDraft>
    variables: TSaveDocWorkingCopyInput
  } | null>(null)
  const conflictPausedRef = useRef(false)
  const saveInFlightRef = useRef(false)
  const rateLimitUntilRef = useRef(0)
  const rateLimitTimerRef = useRef<number | null>(null)
  const latestSaveRef = useRef<() => Promise<void>>(async () => undefined)
  const latestDocIdRef = useRef(draftState.draft.docId)
  const latestCopyIdRef = useRef(draftState.workingCopyId)
  const latestDraftRef = useRef(draftState.draft)
  useLayoutEffect(() => {
    latestCopyIdRef.current = draftState.workingCopyId
    latestDraftRef.current = draftState.draft
  }, [draftState.workingCopyId, draftState.draft])

  const {
    workingCopyId,
    activePage,
    applySaved,
    reconcileConflict,
    dirty,
    draft,
    editable,
    invalid,
    loadStatus,
    saveStatus,
    setSaveError,
    setSaving,
  } = draftState

  useEffect(() => {
    if (latestDocIdRef.current !== draft.docId) {
      if (rateLimitTimerRef.current !== null) window.clearTimeout(rateLimitTimerRef.current)
      rateLimitTimerRef.current = null
      rateLimitUntilRef.current = 0
      failedAutoSaveDraftRef.current = null
      pendingSaveRef.current = null
      conflictPausedRef.current = false
    }
    latestDocIdRef.current = draft.docId
  }, [draft.docId])

  const save = useCallback(async (): Promise<void> => {
    if (
      !activePage?.docId ||
      !workingCopyId ||
      !editable ||
      invalid ||
      loadStatus.loading ||
      saveInFlightRef.current ||
      Date.now() < rateLimitUntilRef.current
    )
      return

    if (
      pendingSaveRef.current &&
      (pendingSaveRef.current.variables.articleId !== activePage.docId ||
        pendingSaveRef.current.variables.workingCopyId !== workingCopyId ||
        pendingSaveRef.current.variables.community !== community)
    )
      pendingSaveRef.current = null

    const startedDraft = pendingSaveRef.current?.startedDraft ?? draft
    conflictPausedRef.current = false
    const requestDocId = startedDraft.docId || activePage.docId
    const nextTitle = startedDraft.title.trim()
    const nextSubtitle = startedDraft.subtitle.trim()

    saveInFlightRef.current = true
    setSaving()

    try {
      if (!pendingSaveRef.current) {
        const nextSlug = await slugify(nextTitle)
        const requestDraft = composeEditorDraft({
          bodyValue: startedDraft.bodyValue,
          docId: requestDocId,
          slug: nextSlug,
          subtitle: nextSubtitle,
          title: nextTitle,
        })
        const input = composeDraftSaveInput(requestDraft, nextSlug)
        const commandId = createCommandHandle({ docId: requestDocId }).commandId
        if (accountScope) {
          const intent = await createCmdIntent({
            accountScope,
            operation: DOC_SAVE_WORKING_COPY_OPERATION,
            targetKey: `community:${community}:${collectionId}:${input.id}:${workingCopyId}`,
            target: { community, collectionId, articleId: input.id, workingCopyId },
            input: {
              value: input.value,
              slug: input.slug,
              subtitle: input.subtitle,
              title: input.title,
              revision: startedDraft.version,
            },
            commandId,
          })
          // Without a local record a lost response can never be recovered, so
          // keep the editor dirty and refuse to send (same rule as comments).
          if (!intent) throw new Error(CMD_INTENT_STORAGE_UNAVAILABLE)
        }
        pendingSaveRef.current = {
          startedDraft,
          unknown: false,
          tracked: Boolean(accountScope),
          requestDraft,
          variables: {
            value: input.value,
            community,
            articleId: input.id,
            workingCopyId,
            slug: input.slug,
            subtitle: input.subtitle,
            title: input.title,
            revision: startedDraft.version,
            commandId,
          },
        }
      }

      const pending = pendingSaveRef.current
      const executeSave = () =>
        executeCommand({
          request: (variables: TSaveDocWorkingCopyInput) =>
            saveDocWorkingCopy<TDocWorkingCopy>(variables),
          variables: pending.variables,
          commandId: pending.variables.commandId,
        })
      const runAttempt = async (): Promise<TDocWorkingCopy> =>
        pending.tracked && accountScope
          ? (await sendCmdIntent(pending.variables.commandId, accountScope, () => executeSave()))
              .result
          : executeSave()
      let savedDraft: TDocWorkingCopy
      try {
        savedDraft = await runAttempt()
      } catch (error) {
        if (!(error instanceof ContentPublishError) || error.code !== 'transport_unknown')
          throw error
        pending.unknown = true
        savedDraft = await runAttempt()
      }
      pendingSaveRef.current = null
      const requestDraft = pending.requestDraft
      failedAutoSaveDraftRef.current = null
      if (rateLimitTimerRef.current !== null) window.clearTimeout(rateLimitTimerRef.current)
      rateLimitTimerRef.current = null
      rateLimitUntilRef.current = 0
      const publishState = composeDraftPublishState(activePage.publishState)

      if (latestDocIdRef.current !== requestDocId || latestCopyIdRef.current !== workingCopyId)
        return

      patchSideTreeChild(activePage.id, { publishState })
      applySaved({
        meta: composeEditorDraftMeta({
          author: null,
          insertedAt: savedDraft?.insertedAt ?? null,
          stage: ARTICLE_STAGE.DRAFT,
          updatedAt: savedDraft?.updatedAt ?? new Date().toISOString(),
        }),
        requestDraft: {
          ...requestDraft,
          docId: savedDraft.articleId || requestDraft.docId,
          slug: savedDraft?.slug || requestDraft.slug,
        },
        savedDraft,
        startedDraft,
      })
      reloadDocsPublishQueue()
    } catch (err) {
      if (latestDocIdRef.current !== requestDocId || latestCopyIdRef.current !== workingCopyId)
        return

      const message = err instanceof Error ? err.message : String(err)
      if (err instanceof ContentPublishError && err.code === 'transport_unknown') {
        if (pendingSaveRef.current) pendingSaveRef.current.unknown = true
      } else if (
        !pendingSaveRef.current?.unknown ||
        isRejectedContentPayload(err) ||
        (err instanceof ContentPublishError &&
          [
            'command_id_conflict',
            'command_result_unavailable',
            'command_result_expired',
            'revision_conflict',
          ].includes(err.code))
      ) {
        pendingSaveRef.current = null
      }
      if (
        err instanceof ContentPublishError &&
        ['revision_conflict', 'command_result_unavailable', 'command_result_expired'].includes(
          err.code,
        )
      ) {
        conflictPausedRef.current = true
        let copy: TDocWorkingCopy | null
        try {
          const data = await browserGraphQLRequest<{ docsEditor: TDocEditorSource }>(S.docsEditor, {
            community,
            collectionId,
            articleId: requestDocId,
          })
          copy = data.docsEditor.workingCopy
        } catch {
          if (latestDocIdRef.current !== requestDocId || latestCopyIdRef.current !== workingCopyId)
            return
          const message = 'The server draft could not be reloaded. Your local edits were preserved.'
          setSaveError(message)
          toast(message, 'error')
          return
        }
        if (latestDocIdRef.current !== requestDocId || latestCopyIdRef.current !== workingCopyId)
          return
        if (
          !copy ||
          copy.id !== workingCopyId ||
          copy.articleId !== requestDocId ||
          copy.scopeType !== 'default'
        ) {
          setSaveError('This editing session has ended. Your local edits were preserved.')
          toast('This editing session has ended. Your local edits were preserved.', 'error')
          return
        }
        const conflictMessage =
          err.code === 'revision_conflict'
            ? 'The server draft changed. Your local edits were preserved.'
            : 'The previous save result could not be confirmed. Your local edits were preserved; review the current draft.'
        reconcileConflict(composeWorkingCopySession(copy, activePage))
        setSaveError(conflictMessage)
        toast(conflictMessage, 'error')
        return
      }
      if (err instanceof ContentPublishError && err.status === 429) {
        const retrySeconds = Number.isFinite(err.retryAfter) ? Math.max(1, err.retryAfter || 1) : 1
        rateLimitUntilRef.current = Date.now() + retrySeconds * 1000
        if (rateLimitTimerRef.current !== null) window.clearTimeout(rateLimitTimerRef.current)
        rateLimitTimerRef.current = window.setTimeout(() => {
          rateLimitTimerRef.current = null
          rateLimitUntilRef.current = 0
          failedAutoSaveDraftRef.current = null
          void latestSaveRef.current()
        }, retrySeconds * 1000)
      }
      failedAutoSaveDraftRef.current = pendingSaveRef.current?.unknown
        ? latestDraftRef.current
        : startedDraft
      setSaveError(message)
      toast(message, 'error')
    } finally {
      saveInFlightRef.current = false
    }
  }, [
    accountScope,
    activePage,
    workingCopyId,
    applySaved,
    community,
    collectionId,
    draft,
    editable,
    invalid,
    loadStatus.loading,
    patchSideTreeChild,
    reconcileConflict,
    setSaveError,
    setSaving,
  ])

  latestSaveRef.current = save

  useEffect(
    () => () => {
      if (rateLimitTimerRef.current !== null) window.clearTimeout(rateLimitTimerRef.current)
    },
    [],
  )

  useEffect(() => registerSaveDocDraft(save), [registerSaveDocDraft, save])

  useEffect(() => {
    if (!accountScope || !activePage?.docId || !workingCopyId) return
    let cancelled = false
    void recoverAccountIntents(accountScope).then((intents) => {
      if (cancelled || pendingSaveRef.current) return
      const targetKey = `community:${community}:${collectionId}:${activePage.docId}:${workingCopyId}`
      const intent = intents.find(
        (item) =>
          item.operation === DOC_SAVE_WORKING_COPY_OPERATION &&
          item.targetKey === targetKey &&
          isCmdIntentRetryable(item),
      )
      if (!intent) return
      const input = intent.input as {
        value: TSaveDocWorkingCopyInput['value']
        slug: string
        subtitle: string
        title: string
        revision: number
      }
      const target = intent.target as {
        community: string
        articleId: string
        workingCopyId: string
      }
      const requestDraft = composeEditorDraft({
        bodyValue: input.value,
        docId: target.articleId,
        slug: input.slug,
        subtitle: input.subtitle,
        title: input.title,
      })
      pendingSaveRef.current = {
        startedDraft: latestDraftRef.current,
        unknown: true,
        tracked: true,
        requestDraft,
        variables: {
          value: input.value,
          community: target.community,
          articleId: target.articleId,
          workingCopyId: target.workingCopyId,
          slug: input.slug,
          subtitle: input.subtitle,
          title: input.title,
          revision: input.revision,
          commandId: intent.commandId,
        },
      }
    })
    return () => {
      cancelled = true
    }
  }, [accountScope, activePage?.docId, community, collectionId, workingCopyId])

  useEffect(() => {
    if (!dirty || !editable || invalid || loadStatus.loading || saveStatus.saving) return
    if (conflictPausedRef.current) return
    if (failedAutoSaveDraftRef.current === draft) return

    const timer = window.setTimeout(() => {
      save()
    }, DOC_AUTO_SAVE_DELAY)

    return () => window.clearTimeout(timer)
  }, [dirty, draft, editable, invalid, loadStatus.loading, save, saveStatus.saving])

  return { save }
}
