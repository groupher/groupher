import { Fragment, useMemo, useRef } from 'react'

import useTrans from '~/hooks/useTrans'

import Controls from '../pagination/Controls'
import { useCommentsListState } from '../useLogic'
import CommentsList from './List'
import useCommentDeepLink from './useCommentDeepLink'

export default function List() {
  const { mode, apiMode, entries, foldedCommentIds } = useCommentsListState()
  const list = useRef<HTMLDivElement>(null)
  const overlay = useCommentDeepLink(list)
  const { t } = useTrans()

  const foldedIdSet = useMemo(() => new Set(foldedCommentIds), [foldedCommentIds])

  return (
    <Fragment>
      {overlay && (
        <section aria-label={t('comment.state.title')}>
          <CommentsList
            mode={mode}
            apiMode={apiMode}
            entries={[overlay]}
            foldedIdSet={foldedIdSet}
          />
        </section>
      )}
      <div ref={list}>
        <CommentsList mode={mode} apiMode={apiMode} entries={entries} foldedIdSet={foldedIdSet} />
      </div>
      <div className='mb-14' />
      <Controls />
    </Fragment>
  )
}
