import { type CSSProperties, type FC } from 'react'

import useTrans from '~/hooks/useTrans'
import useViewingArticle from '~/hooks/useViewingArticle'
import { useArticleQueryContext } from '~/query/ArticleQueryProvider'
import { useCmdIntentRetry } from '~/query/CmdIntentRetry'
import type { TComment, TID } from '~/spec'

import Comment from '../Comment'
import { MODE } from '../constant'
import { passedDate } from '../helper'
import type { TAPIMode, TMode } from '../spec'
import useActions from '../useLogic/useActions'
import DateDivider from './DateDivider'
import RepliesList from './RepliesList'
import useSalon from './salon/list'

type TProps = {
  mode: TMode
  apiMode: TAPIMode
  entries: readonly TComment[]
  foldedIdSet: Set<TID>
}

const COMMENT_VISIBILITY_STYLE: CSSProperties = {
  contentVisibility: 'auto',
  containIntrinsicSize: '360px',
}

const List: FC<TProps> = ({ mode, apiMode, entries, foldedIdSet }) => {
  const s = useSalon()
  const { t } = useTrans()
  const { foldComment } = useActions()
  const { articlePath } = useViewingArticle()
  const articleContext = useArticleQueryContext()
  const cmdIntent = useCmdIntentRetry()

  return (
    <>
      {entries.map((comment, index) => {
        const isFolded = foldedIdSet.has(comment.innerId)
        const innerId = String(comment.innerId)
        const pendingCommandId = innerId.startsWith('pending:')
          ? innerId.slice('pending:'.length)
          : null
        const canRetry =
          !!cmdIntent && pendingCommandId !== null && cmdIntent.pendingIds.has(pendingCommandId)

        return (
          <div
            key={comment.innerId}
            id={`comment-${comment.innerId}`}
            className={s.wrapper}
            style={COMMENT_VISIBILITY_STYLE}
          >
            <Comment
              data={comment}
              apiMode={apiMode}
              hasReplies={comment.hasReplyEntries === true}
              isFolded={isFolded}
            />

            {canRetry && (
              <>
                <button
                  type='button'
                  className={s.retry}
                  disabled={cmdIntent.retryingIds.has(pendingCommandId)}
                  onClick={() => void cmdIntent.retry(pendingCommandId)}
                >
                  {t('comment.action.retry')}
                </button>
                <button
                  type='button'
                  className={s.discard}
                  onClick={() => void cmdIntent.discard(pendingCommandId)}
                >
                  {t('comment.action.discard')}
                </button>
              </>
            )}

            <button
              type='button'
              className={s.mentions}
              onClick={() =>
                articleContext?.showMentions({
                  type: 'COMMENT',
                  articleInnerId: String(articlePath.innerId),
                  commentInnerId: String(comment.innerId),
                })
              }
            >
              {t('mentions_graph.title')}
            </button>

            {mode === MODE.TIMELINE && (
              <DateDivider text={passedDate(entries[index], entries[index + 1])} />
            )}

            {mode === MODE.REPLIES && comment.hasReplyEntries && !isFolded && (
              <RepliesList
                key={`${comment.innerId}`}
                parentId={comment.innerId}
                apiMode={apiMode}
                entries={comment.replies ?? []}
                repliesCount={comment.repliesCount ?? 0}
                participants={comment.replyParticipants ?? []}
                lastReplyAt={comment.lastReplyAt}
                foldedIdSet={foldedIdSet}
              />
            )}

            <button
              type='button'
              className={s.indentLine}
              aria-label={t('comment.collapse_replies')}
              onClick={() => foldComment(comment.innerId)}
            />
          </div>
        )
      })}
    </>
  )
}

export default List
