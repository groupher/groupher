import type { TRichEditorValue } from '@groupher/rich-editor'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { type FC, useEffect, useRef, useState } from 'react'

import { browserGraphQLRequest } from '~/graphql/client'
import useViewingArticle from '~/hooks/useViewingArticle'
import {
  saveArticleBodyWorkingCopy,
  type TSaveArticleBodyWorkingCopyInput,
} from '~/lib/artimentPublisher'
import { ContentPublishError, isRejectedContentPayload } from '~/lib/contentPublisher'
import { invalidatePrefix } from '~/query/invalidation'
import { viewerQueryKeys } from '~/query/key'
import { createCommandHandle } from '~/query/mutation/optimistic/execute'
import useAccount from '~/stores/account/hooks'
import Button from '~/ui/Buttons/Button'
import { toast } from '~/ui/Toaster'
import RichEditor from '~/unit/RichEditor'
import WidgetItemEditor from '~/unit/WidgetItemEditor'
import useChanges from '~/unit/WidgetItemEditor/useChanges'

import S from '../schema'
import useSalon from './salon/body_setting'
import usePublishWorkingCopy from './usePublishWorkingCopy'

type TProps = {
  onBack: () => void
  canPublish?: boolean
}

const parseBodyValue = (json?: string | null): TRichEditorValue => {
  if (!json) return [{ type: 'p', children: [{ text: '' }] }]
  try {
    const value: unknown = JSON.parse(json)
    return Array.isArray(value)
      ? (value as TRichEditorValue)
      : [{ type: 'p', children: [{ text: '' }] }]
  } catch {
    return [{ type: 'p', children: [{ text: '' }] }]
  }
}

const BodySetting: FC<TProps> = ({ onBack, canPublish }) => {
  const s = useSalon()
  const queryClient = useQueryClient()
  const { article, articlePath } = useViewingArticle()
  const { accountScope } = useAccount()
  const articleId = article.id ? String(article.id) : ''
  const community = articlePath?.community ?? ''
  const queryKey = viewerQueryKeys.articleWorkingCopies(
    accountScope || 'anonymous',
    articleId,
    community,
  )
  const workingCopiesQuery = useQuery({
    queryKey,
    queryFn: () => {
      if (!articleId || !community) throw new Error('Article identity is unavailable.')
      return browserGraphQLRequest(S.articleWorkingCopies, { articleId, community })
    },
    enabled: !!accountScope && !!articleId && !!community,
  })
  const workingCopy = workingCopiesQuery.data?.articleWorkingCopies?.find(
    (candidate) => candidate.scopeType === 'default',
  )
  const publish = usePublishWorkingCopy(accountScope, articlePath)
  const snapshot = workingCopy?.publishedSnapshot
  const alreadyPublished =
    snapshot?.sourceWorkingCopyId === workingCopy?.id &&
    snapshot?.sourceRevision === workingCopy?.revision
  const itemChanges = useChanges(JSON.stringify([accountScope, articleId, community]))
  const [editedValue, setEditedValue] = useState<TRichEditorValue | null>(null)
  const [noteEdits, setNoteEdits] = useState<Record<string, string>>({})
  const [editorKey, setEditorKey] = useState(0)
  const [saving, setSaving] = useState(false)
  const [saveError, setSaveError] = useState<string | null>(null)
  const [pendingUnknown, setPendingUnknown] = useState(false)
  const pendingSaveRef = useRef<{
    input: TSaveArticleBodyWorkingCopyInput
    unknown: boolean
  } | null>(null)

  useEffect(() => {
    setNoteEdits({})
    setEditedValue(null)
    setSaveError(null)
    pendingSaveRef.current = null
    setPendingUnknown(false)
  }, [accountScope, articleId, community])

  const value = editedValue ?? (workingCopy ? parseBodyValue(workingCopy.bodyJson) : null)
  const notes = (workingCopy?.annotationNotes ?? []).filter(
    (note) =>
      !itemChanges.edits.some(
        (item) => item.itemType === 'ANNOTATION' && item.id === note.id && item.remove,
      ),
  )
  const changedNotes = notes
    .filter((item) => noteEdits[item.id] !== undefined && noteEdits[item.id] !== item.note)
    .map((item) => ({ id: item.id, note: noteEdits[item.id] }))
  const hasChanges =
    itemChanges.edits.length > 0 ||
    changedNotes.length > 0 ||
    (editedValue !== null &&
      !!workingCopy &&
      JSON.stringify(editedValue) !== JSON.stringify(parseBodyValue(workingCopy.bodyJson)))

  const save = async () => {
    if (saving) return
    if (!workingCopy || !value || !community || !articleId) {
      toast('默认编辑副本尚未加载', 'error')
      return
    }

    const pending = pendingSaveRef.current ?? {
      input: {
        value,
        ...(changedNotes.length > 0 && { annotationNotes: changedNotes }),
        community,
        articleId,
        workingCopyId: workingCopy.id,
        revision: workingCopy.revision,
        ...(itemChanges.edits.length > 0 && { itemEdits: itemChanges.edits }),
        commandId: itemChanges.edits.length
          ? itemChanges.commandId
          : createCommandHandle({ operation: 'article.working_copy.save.body' }).commandId,
      },
      unknown: false,
    }
    pendingSaveRef.current = pending
    setSaving(true)
    setSaveError(null)
    try {
      await saveArticleBodyWorkingCopy(pending.input)
      await workingCopiesQuery.refetch()
      setEditedValue((current) =>
        current !== null && JSON.stringify(current) !== JSON.stringify(pending.input.value)
          ? current
          : null,
      )
      itemChanges.reset()
      setEditorKey((current) => current + 1)
      await invalidatePrefix(
        queryClient,
        viewerQueryKeys.articleWorkingCopiesPrefix(accountScope || 'anonymous', articleId),
      )
      pendingSaveRef.current = null
      setPendingUnknown(false)
      toast('正文已保存到默认编辑副本；公开版本未变')
    } catch (error) {
      const message = error instanceof Error ? error.message : '正文保存失败'
      setSaveError(message)
      const hasRevisionConflict =
        error instanceof ContentPublishError &&
        (error.status === 409 ||
          ['command_result_unavailable', 'command_result_expired'].includes(error.code))
      if (error instanceof ContentPublishError && error.code === 'transport_unknown') {
        pending.unknown = true
        setPendingUnknown(true)
      } else if (
        !pending.unknown ||
        isRejectedContentPayload(error) ||
        hasRevisionConflict ||
        (error instanceof ContentPublishError && error.code === 'command_id_conflict')
      ) {
        pendingSaveRef.current = null
        setPendingUnknown(false)
      }
      if (hasRevisionConflict) {
        await workingCopiesQuery.refetch().catch(() => undefined)
      }
      toast(message, 'error')
    } finally {
      setSaving(false)
    }
  }

  return (
    <div className={s.wrapper}>
      {workingCopiesQuery.isLoading ? <div className={s.note}>正在加载默认编辑副本…</div> : null}
      {!workingCopiesQuery.isLoading && !workingCopy ? (
        <div role='alert' className={s.note}>
          默认编辑副本不可用，无法编辑正文。
        </div>
      ) : null}
      {workingCopy && value ? (
        <div className={s.editor}>
          {notes.map((item) => (
            <label key={item.id} className='block'>
              标注短评
              <textarea
                value={noteEdits[item.id] ?? item.note}
                disabled={saving || pendingUnknown}
                onChange={(event) => setNoteEdits({ ...noteEdits, [item.id]: event.target.value })}
              />
            </label>
          ))}
          {articlePath?.thread === 'POST' && (
            <WidgetItemEditor
              key={JSON.stringify([accountScope, articleId, community])}
              target={{ article: articlePath, workingCopyId: workingCopy.id }}
              changes={itemChanges}
              disabled={saving || pendingUnknown}
            />
          )}
          <RichEditor
            key={`${workingCopy.revision}:${editorKey}`}
            fluid
            defaultValue={value}
            onChange={(nextValue) => {
              setEditedValue(nextValue)
              setSaveError(null)
            }}
          />
        </div>
      ) : null}
      <div className={s.note}>保存后可继续编辑。发布后，读者即可看到此次修改。</div>
      {publish.error && (
        <div role='alert' className={s.error}>
          {publish.error.message}
        </div>
      )}
      {saveError ? (
        <div role='alert' className={s.error}>
          {saveError}。本地正文仍保留，请核对后重试。
        </div>
      ) : null}
      <div className={s.footer}>
        <button type='button' className={s.back} onClick={onBack}>
          返回
        </button>
        <Button
          size='small'
          loading={saving || workingCopiesQuery.isFetching}
          disabled={
            saving ||
            publish.isPending ||
            itemChanges.busy ||
            (!hasChanges && !pendingUnknown) ||
            !workingCopy ||
            workingCopiesQuery.isFetching
          }
          onClick={save}
          space={3}
        >
          保存正文
        </Button>
        {canPublish && workingCopy && snapshot && (
          <Button
            size='small'
            loading={publish.isPending}
            disabled={
              saving ||
              hasChanges ||
              itemChanges.busy ||
              pendingUnknown ||
              publish.isPending ||
              workingCopiesQuery.isFetching ||
              alreadyPublished
            }
            onClick={() =>
              publish.mutate({
                articleId,
                community,
                source: { workingCopyId: workingCopy.id, revision: workingCopy.revision },
                expectedPublicSnapshotId: snapshot.id,
              })
            }
          >
            发布修改
          </Button>
        )}
      </div>
    </div>
  )
}

export default BodySetting
