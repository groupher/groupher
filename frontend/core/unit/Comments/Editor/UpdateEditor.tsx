import type { TWidgetItemEdit } from '@groupher/contracts/content-publish'
import { useQuery } from '@tanstack/react-query'
import { type FC, memo, useState } from 'react'

import { browserGraphQLRequest } from '~/graphql/client'
import useTrans from '~/hooks/useTrans'
import useViewingArticle from '~/hooks/useViewingArticle'
import { viewerQueryKeys } from '~/query/key'
import { isRecoverableCmdIntentError } from '~/query/mutation/cmdIntent'
import { postPageAnnotations } from '~/schemas/pages/post'
import type { TSubmitState } from '~/spec'
import useAccount from '~/stores/account/hooks'
import CustomScroller from '~/ui/CustomScroller'
import LavaLampLoading from '~/ui/Loading/LavaLampLoading'
import WidgetItemEditor from '~/unit/WidgetItemEditor'
import useChanges from '~/unit/WidgetItemEditor/useChanges'

import useActions from '../useLogic/useActions'
import BodyEditor from './BodyEditor'
import Footer from './Footer'
import useSalon from './salon/update_editor'

type TProps = {
  body: string
  submitState: TSubmitState
  innerId: string | null
}

const UpdateEditor: FC<TProps> = ({ innerId, body, submitState }) => {
  const s = useSalon()
  const { commentOnChange, updateComment, closeUpdateEditor } = useActions()
  const { t } = useTrans()

  const { articlePath: article } = useViewingArticle()
  const account = useAccount()
  const scope = JSON.stringify([account.accountScope, article, innerId])
  const itemChanges = useChanges(scope)
  const [originalBody] = useState(body)
  const [edits, setEdits] = useState<Record<string, string>>({})
  const { data } = useQuery({
    queryKey: viewerQueryKeys.pageAnnotations(
      account.accountScope ?? 'anonymous',
      article?.community ?? '',
      String(article?.innerId ?? ''),
    ),
    queryFn: ({ signal }) =>
      browserGraphQLRequest(
        postPageAnnotations,
        { article, community: article.community },
        { signal },
      ),
    enabled: !!innerId && article?.thread === 'POST' && !account.loading,
    gcTime: 0,
  })
  const notes = (data?.post?.pageAnnotations ?? []).filter(
    (item) => item.commentInnerId === innerId,
  )
  const changes = notes
    .filter((item) => edits[item.id] !== undefined && edits[item.id] !== item.note)
    .map((item) => ({ id: item.id, note: edits[item.id] }))
  const keepPublishedBody =
    body === originalBody && (itemChanges.edits.length > 0 || changes.length > 0)
  const [pending, setPending] = useState<{
    scope: string
    keepPublishedBody: boolean
    body: string
    commandId: string
    notes: typeof changes
    items: TWidgetItemEdit[]
  } | null>(null)
  const [error, setError] = useState('')
  const retry = pending?.scope === scope ? pending : null
  const save = async () => {
    if (itemChanges.busy) return
    const current = retry ?? {
      scope,
      keepPublishedBody,
      body,
      commandId: itemChanges.commandId,
      items: itemChanges.edits,
      notes: changes.filter(
        (note) =>
          !itemChanges.edits.some(
            (item) => item.itemType === 'ANNOTATION' && item.id === note.id && item.remove,
          ),
      ),
    }
    try {
      setError('')
      await updateComment(
        current.notes,
        current.items,
        current.commandId,
        current.body,
        current.keepPublishedBody,
      )
      setPending(null)
    } catch (error) {
      if (isRecoverableCmdIntentError(error)) setPending(current)
      setError(error instanceof Error ? error.message : '保存失败，请重试')
    }
  }
  return (
    <div className={s.wrapper}>
      <div className={s.header}>{t('comment.update.title')}</div>
      <CustomScroller direction='vertical' height='320px' showShadow={false} autoHide={false}>
        <div className={s.editorWrapper} inert={!!retry || submitState.publishing}>
          {innerId ? (
            <BodyEditor body={body} onChange={(v) => commentOnChange(v)} />
          ) : (
            <LavaLampLoading top={10} left={30} />
          )}
          {innerId && article?.thread === 'POST' && (
            <WidgetItemEditor
              key={scope}
              target={{ article, commentInnerId: innerId }}
              changes={itemChanges}
            />
          )}
          {notes
            .filter(
              (note) =>
                !itemChanges.edits.some(
                  (item) => item.itemType === 'ANNOTATION' && item.id === note.id && item.remove,
                ),
            )
            .map((item) => (
              <label key={item.id} className='block'>
                标注短评
                <textarea
                  value={edits[item.id] ?? item.note}
                  onChange={(event) => setEdits({ ...edits, [item.id]: event.target.value })}
                />
              </label>
            ))}
        </div>
      </CustomScroller>

      <div className={s.footer}>
        {error && <p role='alert'>{error}</p>}
        <Footer
          disabled={itemChanges.busy}
          keepPublishedBody={retry?.keepPublishedBody ?? keepPublishedBody}
          label={t('comment.submit.update')}
          submitState={submitState}
          body={body}
          onPublish={() => void save()}
          onCancel={closeUpdateEditor}
        />
      </div>
    </div>
  )
}

export default memo(UpdateEditor)
