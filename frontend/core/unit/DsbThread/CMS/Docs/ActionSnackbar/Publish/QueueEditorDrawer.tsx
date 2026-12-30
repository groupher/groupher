import type { TRichEditorValue } from '@groupher/rich-editor'
import { useEffect, useMemo, useRef, useState, type FC } from 'react'

import TYPE from '~/const/type'
import { browserGraphQLRequest } from '~/graphql/client'
import useTrans from '~/hooks/useTrans'
import { saveDocQueueCopy, type TSaveDocQueueCopyInput } from '~/lib/artimentPublisher'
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
import BaseDrawer from '~/ui/Drawer'
import { queueMemberEditor } from '~/unit/DocThread/schema'
import useWorkspaceEditGuard from '~/unit/DsbThread/SideMenu/useWorkspaceEditGuard'

import Body from '../../Editor/Article/Body'
import Preview from '../../Editor/Article/Body/Preview'
import { parseEditorValue } from '../../Editor/Article/helper'
import type { TDocWorkingCopy } from '../../Editor/Article/spec'
import { DOC_EDITOR_MODE } from '../../Editor/constant'
import ConfirmDeleteModal from '../../Editor/SideTree/ConfirmDeleteModal'
import useSalon from './salon/queue_editor'

type TProps = {
  collectionId: string
  articleId: string
  onClose: () => void
  onSaved: () => void
}

type TDraft = { title: string; subtitle: string; slug: string; body: TRichEditorValue }
const signature = (draft: TDraft): string => JSON.stringify(draft)

const DOC_SAVE_QUEUE_COPY_OPERATION = 'doc.save_queue_copy'
const CMD_INTENT_STORAGE_UNAVAILABLE =
  'Local save failed: this queue copy could not be recorded, so the server was not contacted. Your edits are preserved.'

const QueueEditorDrawer: FC<TProps> = ({ collectionId, articleId, onClose, onSaved }) => {
  const s = useSalon()
  const { t } = useTrans()
  const { accountScope } = useAccount()
  const { slug: community } = useCommunity()
  const pendingSaveRef = useRef<{
    started: TDraft
    unknown: boolean
    tracked: boolean
    persisted: TDraft
    variables: TSaveDocQueueCopyInput
  } | null>(null)
  const recoveryCandidateRef = useRef<{ started: TDraft; persisted: TDraft } | null>(null)
  const generationRef = useRef(0)
  const [draft, setDraft] = useState<TDraft | null>(null)
  const [baseline, setBaseline] = useState('')
  const [expectedQueueRevision, setExpectedQueueRevision] = useState<number | null>(null)
  const [workingCopyId, setWorkingCopyId] = useState<string | null>(null)
  const [workRevision, setWorkRevision] = useState<number | null>(null)
  const [saving, setSaving] = useState(false)
  const [recoveryBlocked, setRecoveryBlocked] = useState(false)
  const [pendingUnknown, setPendingUnknown] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [confirmClose, setConfirmClose] = useState(false)
  const [confirmResolution, setConfirmResolution] = useState<'local' | 'remote' | null>(null)
  const [remoteConflict, setRemoteConflict] = useState<{
    draft: TDraft
    queueRevision: number
    workRevision: number
  } | null>(null)
  const [editorVersion, setEditorVersion] = useState(0)
  const dirty = useMemo(() => !!draft && signature(draft) !== baseline, [draft, baseline])
  useWorkspaceEditGuard(dirty || recoveryBlocked || pendingUnknown, saving)

  useEffect(() => {
    let cancelled = false
    generationRef.current += 1
    pendingSaveRef.current = null
    recoveryCandidateRef.current = null
    setPendingUnknown(false)
    setSaving(false)
    setDraft(null)
    setBaseline('')
    setWorkingCopyId(null)
    setWorkRevision(null)
    setExpectedQueueRevision(null)
    setError(null)
    setRecoveryBlocked(false)
    setRemoteConflict(null)
    setConfirmResolution(null)
    if (!accountScope) return
    browserGraphQLRequest<{
      docsQueueMember: {
        queueRevision: number
        workingCopy: TDocWorkingCopy
      } | null
    }>(queueMemberEditor, {
      community,
      collectionId,
      articleId,
    })
      .then((data) => {
        if (cancelled) return
        const member = data.docsQueueMember
        if (!member || member.workingCopy.scopeType !== 'workspace')
          throw new Error('Queue copy not found')
        const copy = member.workingCopy
        const loaded = {
          title: copy.title,
          subtitle: copy.threadFields?.subtitle ?? '',
          slug: copy.slug ?? '',
          body: parseEditorValue(copy.bodyJson),
        }
        setDraft(loaded)
        setBaseline(signature(loaded))
        setWorkingCopyId(copy.id)
        setWorkRevision(copy.revision)
        setExpectedQueueRevision(member.queueRevision)
      })
      .catch((err) => {
        if (!cancelled) setError(err instanceof Error ? err.message : String(err))
      })
    return () => {
      cancelled = true
    }
  }, [accountScope, articleId, community, collectionId])

  useEffect(() => {
    if (!accountScope || !draft || expectedQueueRevision === null || workRevision === null) return
    let cancelled = false
    void recoverAccountIntents(accountScope).then((intents) => {
      if (cancelled || pendingSaveRef.current) return
      const targetKey = `community:${community}:${collectionId}:${articleId}`
      const intent = intents.find(
        (item) =>
          item.operation === DOC_SAVE_QUEUE_COPY_OPERATION &&
          item.targetKey === targetKey &&
          isCmdIntentRetryable(item),
      )
      if (!intent) return
      const input = intent.input as {
        value: TRichEditorValue
        title: string
        subtitle: string
        slug: string
        revision: number
        queueRevision: number
      }
      const target = intent.target as { community: string; collectionId: string; articleId: string }
      const started: TDraft = {
        title: input.title,
        subtitle: input.subtitle,
        slug: input.slug,
        body: input.value,
      }
      const persisted = { ...started }
      pendingSaveRef.current = {
        started,
        unknown: true,
        tracked: true,
        persisted,
        variables: {
          value: input.value,
          community: target.community,
          collectionId: target.collectionId,
          articleId: target.articleId,
          title: input.title,
          subtitle: input.subtitle,
          slug: input.slug,
          revision: input.revision,
          queueRevision: input.queueRevision,
          commandId: intent.commandId,
        },
      }
      setPendingUnknown(true)
    })
    return () => {
      cancelled = true
    }
  }, [accountScope, articleId, community, collectionId, draft, expectedQueueRevision, workRevision])

  const requestClose = (): void => {
    if (saving) return
    if (dirty || recoveryBlocked || pendingUnknown) setConfirmClose(true)
    else onClose()
  }

  const reloadRecovery = async (): Promise<void> => {
    const generation = generationRef.current
    setSaving(true)
    setRemoteConflict(null)
    try {
      const data = await browserGraphQLRequest<{
        docsQueueMember: { queueRevision: number; workingCopy: TDocWorkingCopy } | null
      }>(queueMemberEditor, { community, collectionId, articleId })
      if (generation !== generationRef.current) return
      const member = data.docsQueueMember
      const copy = member?.workingCopy
      const serverDraft = copy && {
        title: copy.title,
        subtitle: copy.threadFields?.subtitle ?? '',
        slug: copy.slug ?? '',
        body: parseEditorValue(copy.bodyJson),
      }
      const candidate = recoveryCandidateRef.current
      const matchesCandidate =
        candidate && serverDraft && signature(serverDraft) === signature(candidate.persisted)
      if (
        copy?.id === workingCopyId &&
        serverDraft &&
        (signature(serverDraft) === baseline || matchesCandidate)
      ) {
        setRemoteConflict(null)
        setExpectedQueueRevision(member.queueRevision)
        setWorkRevision(copy.revision)
        if (matchesCandidate && candidate) {
          setBaseline(signature(serverDraft))
          setDraft(
            (current) =>
              current && {
                ...current,
                title:
                  current.title === candidate.started.title ? serverDraft.title : current.title,
                subtitle:
                  current.subtitle === candidate.started.subtitle
                    ? serverDraft.subtitle
                    : current.subtitle,
                slug: current.slug === candidate.started.slug ? serverDraft.slug : current.slug,
              },
          )
          onSaved()
        }
        recoveryCandidateRef.current = null
        setRecoveryBlocked(false)
        setError('The queue was reloaded. Your local edits are preserved; review and save again.')
      } else {
        setRemoteConflict(
          copy?.id === workingCopyId && copy.scopeType === 'workspace' && member && serverDraft
            ? {
                draft: serverDraft,
                queueRevision: member.queueRevision,
                workRevision: copy.revision,
              }
            : null,
        )
        setError(
          'The queue copy changed or was removed. Your local edits are preserved; copy them before discarding and closing.',
        )
      }
    } catch {
      if (generation === generationRef.current)
        setError('The queue could not be reloaded. Your local edits are preserved.')
    } finally {
      if (generation === generationRef.current) setSaving(false)
    }
  }

  const resolveConflict = (): void => {
    if (!remoteConflict || !confirmResolution) return
    setExpectedQueueRevision(remoteConflict.queueRevision)
    setWorkRevision(remoteConflict.workRevision)
    setBaseline(signature(remoteConflict.draft))
    if (confirmResolution === 'remote') {
      setDraft(remoteConflict.draft)
      setEditorVersion((version) => version + 1)
    }
    recoveryCandidateRef.current = null
    pendingSaveRef.current = null
    setPendingUnknown(false)
    setRecoveryBlocked(false)
    setRemoteConflict(null)
    setConfirmResolution(null)
    setError(null)
  }

  const save = async (): Promise<void> => {
    if (
      !draft ||
      !workRevision ||
      expectedQueueRevision === null ||
      (!pendingSaveRef.current && (!dirty || !draft.title.trim())) ||
      saving ||
      recoveryBlocked
    )
      return
    const generation = generationRef.current
    setSaving(true)
    setError(null)
    try {
      if (!pendingSaveRef.current) {
        const started = draft
        const slug = started.slug.trim() || (await slugify(started.title.trim()))
        if (generation !== generationRef.current) return
        const persisted = {
          ...started,
          title: started.title.trim(),
          subtitle: started.subtitle.trim(),
          slug,
        }
        const commandId = createCommandHandle({ articleId, collectionId }).commandId
        if (accountScope) {
          const intent = await createCmdIntent({
            accountScope,
            operation: DOC_SAVE_QUEUE_COPY_OPERATION,
            targetKey: `community:${community}:${collectionId}:${articleId}`,
            target: { community, collectionId, articleId },
            input: {
              value: started.body,
              title: persisted.title,
              subtitle: persisted.subtitle,
              slug,
              revision: workRevision,
              queueRevision: expectedQueueRevision,
            },
            commandId,
          })
          // Without a local record a lost response can never be recovered, so
          // keep the draft and refuse to send (same rule as the article draft).
          if (!intent) throw new Error(CMD_INTENT_STORAGE_UNAVAILABLE)
        }
        pendingSaveRef.current = {
          started,
          unknown: false,
          tracked: Boolean(accountScope),
          persisted,
          variables: {
            value: started.body,
            community,
            collectionId,
            articleId,
            title: persisted.title,
            subtitle: persisted.subtitle,
            slug,
            revision: workRevision,
            queueRevision: expectedQueueRevision,
            commandId,
          },
        }
      }
      const { started, persisted, variables } = pendingSaveRef.current
      const pending = pendingSaveRef.current
      const executeSave = () =>
        executeCommand({
          request: (input: TSaveDocQueueCopyInput) =>
            saveDocQueueCopy<{ queueRevision: number; workingCopyRevision: number }>(input),
          variables,
          commandId: variables.commandId,
        })
      const result =
        pending.tracked && accountScope
          ? (await sendCmdIntent(variables.commandId, accountScope, () => executeSave())).result
          : await executeSave()
      if (generation !== generationRef.current) return
      pendingSaveRef.current = null
      setPendingUnknown(false)
      setExpectedQueueRevision(result.queueRevision)
      setWorkRevision(result.workingCopyRevision)
      setBaseline(signature(persisted))
      setDraft(
        (current) =>
          current && {
            ...current,
            title: current.title === started.title ? persisted.title : current.title,
            subtitle: current.subtitle === started.subtitle ? persisted.subtitle : current.subtitle,
            slug: current.slug === started.slug ? persisted.slug : current.slug,
          },
      )
      onSaved()
    } catch (err) {
      if (generation !== generationRef.current) return
      const pending = pendingSaveRef.current
      if (err instanceof ContentPublishError && err.code === 'transport_unknown') {
        if (pendingSaveRef.current) pendingSaveRef.current.unknown = true
        setPendingUnknown(true)
      } else if (
        !pendingSaveRef.current?.unknown ||
        isRejectedContentPayload(err) ||
        (err instanceof ContentPublishError &&
          [
            'command_id_conflict',
            'command_result_unavailable',
            'command_result_expired',
            'docs_queue_version_conflict',
            'docs_queue_copy_revision_conflict',
            'revision_conflict',
          ].includes(err.code))
      ) {
        pendingSaveRef.current = null
        setPendingUnknown(false)
      }
      if (
        err instanceof ContentPublishError &&
        [
          'docs_queue_version_conflict',
          'docs_queue_copy_revision_conflict',
          'revision_conflict',
          'command_result_unavailable',
          'command_result_expired',
        ].includes(err.code)
      ) {
        setRecoveryBlocked(true)
        recoveryCandidateRef.current = pending?.unknown ? pending : null
        await reloadRecovery()
        return
      }
      setError(err instanceof Error ? err.message : String(err))
    } finally {
      if (generation === generationRef.current) setSaving(false)
    }
  }

  return (
    <BaseDrawer show onClose={requestClose} type={TYPE.DRAWER.DOC_PUBLISH} wide>
      <ConfirmDeleteModal
        message={confirmClose ? t('dsb.doc.queue.editor_discard') : null}
        confirmLabel={t('dsb.doc.queue.editor_discard_confirm')}
        onCancel={() => setConfirmClose(false)}
        onConfirm={onClose}
      />
      <ConfirmDeleteModal
        message={
          confirmResolution ? t(`dsb.doc.queue.conflict_confirm_${confirmResolution}`) : null
        }
        confirmLabel={t('dsb.doc.queue.conflict_confirm')}
        onCancel={() => setConfirmResolution(null)}
        onConfirm={resolveConflict}
      />
      <div className={s.wrapper}>
        <div className={s.header}>
          <div className={s.title}>{t('dsb.doc.queue.editor_title')}</div>
          <button
            type='button'
            className={s.close}
            onClick={requestClose}
            aria-label={t('dsb.doc.queue.close')}
          >
            ×
          </button>
        </div>
        <div className={s.body}>
          {draft && (
            <>
              <input
                className={s.input}
                aria-label={t('dsb.doc.queue.editor_title_field')}
                value={draft.title}
                onChange={(event) => setDraft({ ...draft, title: event.target.value })}
              />
              <input
                className={s.input}
                aria-label={t('dsb.doc.queue.editor_subtitle_field')}
                value={draft.subtitle}
                onChange={(event) => setDraft({ ...draft, subtitle: event.target.value })}
              />
              <input
                className={s.input}
                aria-label={t('dsb.doc.queue.editor_slug_field')}
                value={draft.slug}
                onChange={(event) => setDraft({ ...draft, slug: event.target.value })}
              />
              <Body
                editorKey={`${workingCopyId ?? articleId}:${editorVersion}`}
                imageScope={
                  workingCopyId
                    ? { source: 'workingCopy', community, collectionId, articleId, workingCopyId }
                    : undefined
                }
                value={draft.body}
                mode={DOC_EDITOR_MODE.EDIT}
                onChange={(body) =>
                  setDraft((current) => (current ? { ...current, body } : current))
                }
              />
            </>
          )}
          {error && (
            <div className={s.error} role='alert'>
              {error}
            </div>
          )}
          {remoteConflict && (
            <section className={s.conflict} aria-label={t('dsb.doc.queue.conflict_remote')}>
              <strong>{t('dsb.doc.queue.conflict_remote')}</strong>
              <div>
                {t('dsb.doc.queue.editor_title_field')}: {remoteConflict.draft.title}
              </div>
              <div>
                {t('dsb.doc.queue.editor_subtitle_field')}: {remoteConflict.draft.subtitle}
              </div>
              <div>
                {t('dsb.doc.queue.editor_slug_field')}: {remoteConflict.draft.slug}
              </div>
              <Preview
                imageScope={
                  workingCopyId
                    ? { source: 'workingCopy', community, collectionId, articleId, workingCopyId }
                    : undefined
                }
                value={remoteConflict.draft.body}
              />
              <button
                type='button'
                className={s.save}
                disabled={saving}
                onClick={() => setConfirmResolution('local')}
              >
                {t('dsb.doc.queue.conflict_keep_local')}
              </button>
              <button
                type='button'
                className={s.save}
                disabled={saving}
                onClick={() => setConfirmResolution('remote')}
              >
                {t('dsb.doc.queue.conflict_use_remote')}
              </button>
            </section>
          )}
        </div>
        <div className={s.footer}>
          {recoveryBlocked && !remoteConflict && (
            <button type='button' className={s.save} disabled={saving} onClick={requestClose}>
              {t('dsb.doc.queue.editor_discard_close')}
            </button>
          )}
          {recoveryBlocked && (
            <button
              type='button'
              className={s.save}
              disabled={saving}
              onClick={() => void reloadRecovery()}
            >
              {t('dsb.activity.retry')}
            </button>
          )}
          <button
            type='button'
            className={s.save}
            disabled={
              !draft ||
              saving ||
              recoveryBlocked ||
              (!pendingUnknown && (!dirty || !draft.title.trim()))
            }
            onClick={() => void save()}
          >
            {t('dsb.doc.queue.editor_save')}
          </button>
        </div>
      </div>
    </BaseDrawer>
  )
}

export default QueueEditorDrawer
