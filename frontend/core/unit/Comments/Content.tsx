/*
 *
 * Comments
 *
 */

import { type FC, lazy, Suspense } from 'react'

import { ANCHOR } from '~/const/dom'
// import NoticeBar from '~/ui/NoticeBar'

import { API_MODE } from './constant'
// import LockedMessage from './LockedMessage'
import HeadBar from './HeadBar'
import List from './List'
import useSalon from './salon'
import type { TAPIMode } from './spec'
import { useCommentsEditState, useCommentsRootState } from './useLogic'
import useActions from './useLogic/useActions'

const Editor = lazy(() => import('./Editor'))

type TProps = {
  apiMode?: TAPIMode
  locked?: boolean
}

const CommentsContent: FC<TProps> = ({ locked: _locked = false, apiMode = API_MODE.ARTICLE }) => {
  const s = useSalon()
  const { totalCount } = useCommentsRootState()
  const editState = useCommentsEditState()
  useActions()

  return (
    <div id={ANCHOR.COMMENTS_ID} className={s.wrapper}>
      {apiMode === API_MODE.ARTICLE &&
        (editState.showUpdateEditor || editState.showReplyEditor) && (
          <Suspense fallback={null}>
            <Editor editState={editState} />
          </Suspense>
        )}

      {/* <br />
      <NoticeBar
        type="lock"
        content="关闭了讨论: 已解决"
        timestamp={new Date().toLocaleDateString()}
        user={{ nickname: 'Bot' }}
        isArticleAuthor={false}
      /> */}
      {totalCount > 0 && <HeadBar />}
      <List />
    </div>
  )
}

export default CommentsContent
