import type { FC } from 'react'

import useTrans from '~/hooks/useTrans'
import Img from '~/Img'
import type { TComment } from '~/spec'
import ImgFallback from '~/ui/ImgFallback'
import TimeAgo from '~/ui/TimeAgo'
import WidgetSourceLabel from '~/unit/PostThread/WidgetSourceLabel'

import { useCommentFeed } from '../../pagination/context'
import useSalon from '../salon/header/article'

type TProps = {
  data: TComment
  showInnerRef: boolean
  isReply: boolean
}

const CommentHeader: FC<TProps> = ({ data, showInnerRef, isReply }) => {
  const s = useSalon()
  const { t } = useTrans()

  const {
    collection: { article },
  } = useCommentFeed()
  const author = data.author ?? {}
  const meta = data.meta ?? {}

  return (
    <div className={s.wrapper}>
      {isReply && (
        <div className={s.replyCurveBox}>
          <div className={s.replyCurve}></div>
        </div>
      )}
      <Img
        className={s.avatar}
        src={author.avatar ?? data.publicAuthor?.avatar ?? ''}
        fallback={<ImgFallback user={author} right={2.5} />}
      />
      <div className={s.headerInfo}>
        <div className={s.baseInfo}>
          <div className={s.user}>
            <div className={s.nickname}>{author.nickname ?? data.publicAuthor?.nickname}</div>
            {data.source === 'widget' && article.thread === 'POST' && (
              <WidgetSourceLabel
                community={article.community}
                innerId={String(article.innerId)}
                commentInnerId={data.innerId}
              />
            )}
            {data.isArticleAuthor && (
              <div className={s.authorTag}>{t('comment.header.post_author')}</div>
            )}
            {showInnerRef && meta.isReplyToOthers && (
              <div className={s.refToOther}>
                <div className={s.refLabel}>{t('comment.header.reply_to')}</div>
                <div className={s.refUser}>
                  {data.replyToComment?.author?.nickname ||
                    data.replyToComment?.publicAuthor?.nickname ||
                    '原评论不可见'}
                </div>
              </div>
            )}
            <div className={s.createDate}>
              {data.insertedAt && <TimeAgo datetime={data.insertedAt} />}
            </div>
          </div>

          <div className={s.floorNum}>
            #<span className='mr-0.5' />
            {data.floor}
          </div>
          <div className='mr-2.5' />
        </div>

        {author.bio && <div className={s.shortBio}>{author.bio}</div>}
      </div>
    </div>
  )
}

export default CommentHeader
