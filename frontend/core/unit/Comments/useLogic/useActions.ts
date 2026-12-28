import { equals, isEmpty, reject } from 'ramda'
import { useContext } from 'react'

import type { TComment, TID } from '~/spec'
import { StoreContext as CommentsStoreContext } from '~/stores/comments/context'
import type { TStore as TCommentsStore } from '~/stores/comments/spec'
import persist from '~/utils/persist'

import type { TMode } from '../spec'
import useCommentQueryState from './queryState'
import useQuery from './useQuery'

export type TActions = {
  onModeChange: (mode: TMode) => void
  commentOnChange: (v: string) => void
  openEditor: () => void
  closeEditor: () => void
  openReplyEditor: (comment: TComment) => void
  closeUpdateEditor: () => void
  setWordsCountState: (wordsCountReady: boolean) => void
  clearDraft: () => void
  onReplyEditorClose: () => void
  saveDraftIfNeed: (content: string) => void
  foldComment: (id: TID) => void
  expandComment: (id: TID) => void
  foldAllComments: () => void
  expandAllComments: () => void
  closeReplyEditor: () => void
} & ReturnType<typeof useQuery>

/** Exposes actions state and actions through the shared React hook boundary. */
export default function useActions(): TActions {
  const commentsStore = useContext(CommentsStoreContext) as TCommentsStore | null
  if (!commentsStore) {
    throw new Error('useActions must be used within a Comments store provider')
  }

  const queryActions = useQuery()
  const { data } = useCommentQueryState()

  const onModeChange = (mode: TMode): void => {
    commentsStore.commit({ mode })
  }

  const commentOnChange = (v: string): void => {
    if (commentsStore.showUpdateEditor) commentsStore.commit({ updateBody: v })
    else if (commentsStore.showReplyEditor) commentsStore.commit({ replyBody: v })
    else commentsStore.commit({ commentBody: v })
  }

  const openEditor = (): void => {
    commentsStore.commit({ showEditor: true })
  }

  const closeEditor = (): void => commentsStore.commit({ showEditor: false })

  const openReplyEditor = (comment: TComment): void => {
    commentsStore.commit({
      showReplyEditor: true,
      replyToComment: comment,
    })
  }

  const closeUpdateEditor = (): void => {
    commentsStore.commit({
      showUpdateEditor: false,
      updateBodyVersion: null,
      updateInnerId: null,
    })
  }

  const setWordsCountState = (wordsCountReady: boolean): void => {
    commentsStore.commit({ wordsCountReady })
  }

  const onReplyEditorClose = (): void => {
    commentsStore.commit({ showReplyEditor: false })
  }

  const saveDraftIfNeed = (content: string): void => {
    if (isEmpty(content)) return
    const curDraftContent = persist.get('recentDraft')

    if (curDraftContent !== content) persist.set('recentDraft', content)
  }

  const clearDraft = (): void => persist.remove('recentDraft')

  const foldComment = (id: TID): void => {
    const foldedCommentIds = [id, ...commentsStore.foldedCommentIds]
    commentsStore.commit({
      foldedCommentIds,
      expandedCommentIds: commentsStore.expandedCommentIds.filter(
        (value) => !foldedCommentIds.includes(value),
      ),
    })
  }

  const expandComment = (id: TID): void => {
    const foldedCommentIds = reject(equals(id), commentsStore.foldedCommentIds) as string[]
    commentsStore.commit({
      foldedCommentIds,
      expandedCommentIds: [...new Set([...commentsStore.expandedCommentIds, id])],
    })
  }

  const foldAllComments = (): void => {
    const foldedCommentIds = (data?.entries || []).map((comment) => comment.innerId)
    commentsStore.commit({ foldedCommentIds })
  }

  const expandAllComments = (): void =>
    commentsStore.commit({
      foldedCommentIds: [],
      expandedCommentIds: [
        ...new Set([
          ...(data?.entries || []).flatMap((comment) => [
            comment.innerId,
            ...(comment.replies || []).map((reply) => reply.innerId),
          ]),
          ...commentsStore.expandedCommentIds,
        ]),
      ],
    })

  const closeReplyEditor = (): void => {
    commentsStore.commit({ replyToComment: null })
  }

  return {
    ...queryActions,
    onModeChange,
    commentOnChange,
    openEditor,
    closeEditor,
    openReplyEditor,
    closeUpdateEditor,
    setWordsCountState,
    clearDraft,
    onReplyEditorClose,
    saveDraftIfNeed,
    foldComment,
    expandComment,
    foldAllComments,
    expandAllComments,
    closeReplyEditor,
  }
}
