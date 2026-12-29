import type { FC } from 'react'

import { UPVOTE_LAYOUT } from '~/const/layout'
import { displayArticleUpvotes } from '~/query/mutation/upvoteDisplay'
import type { TArticleStats, TArticleViewerState, TPost } from '~/spec'
import TimeAgo from '~/ui/TimeAgo'
import PostTicketProgress from '~/unit/PostTicketProgress'
import Upvote from '~/unit/Upvote'

import useSalon from '../salon/cover_layout/footer'

type TProps = {
  article: TPost
  stats: TArticleStats | null
  viewerState: TArticleViewerState
  ticketProgress?: import('~/spec').TPostTicketProgress | null
}

const Footer: FC<TProps> = ({ article, stats, viewerState, ticketProgress }) => {
  const s = useSalon()

  const { meta, insertedAt } = article

  return (
    <div className={s.wrapper}>
      <Upvote
        count={displayArticleUpvotes(stats, viewerState)}
        avatarList={meta?.latestUpvotedUsers}
        viewerHasUpvoted={Boolean(viewerState.viewerHasUpvoted)}
        type={UPVOTE_LAYOUT.GENERAL}
        left={-2}
        top={-1}
      />
      <div className='grow' />
      <PostTicketProgress progress={ticketProgress} cat={article.cat} />
      <div className={s.createTime}>{insertedAt && <TimeAgo datetime={insertedAt} />}</div>
    </div>
  )
}

export default Footer
