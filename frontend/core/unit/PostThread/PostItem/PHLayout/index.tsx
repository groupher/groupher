import type { FC } from 'react'

import { UPVOTE_LAYOUT } from '~/const/layout'
import { THREAD_PATH } from '~/const/thread'
import usePreviewItemActive from '~/hooks/usePreviewItemActive'
import Img from '~/Img'
import useArticleUpvote from '~/query/mutation/useArticleUpvote'
import type { TArticleState, TPost } from '~/spec'
import ImgFallback from '~/ui/ImgFallback'
import Upvote from '~/unit/Upvote'

import ArticlePinLabel from '../../ArticlePinLabel'
import useSalon from '../salon/ph_layout'
import Body from './Body'
import Header from './Header'

type TProps = {
  viewModel: TArticleState<TPost>
}

const DigestView: FC<TProps> = ({ viewModel }) => {
  const { content: article, stats, viewerState } = viewModel
  const isActive = usePreviewItemActive(String(article.innerId ?? ''), THREAD_PATH.POST)
  const s = useSalon({ active: isActive })
  const { author } = article
  const { count, isUpvoted, error, toggle } = useArticleUpvote(article, stats, viewerState)

  return (
    <div className={s.wrapper}>
      <ArticlePinLabel isPinned={article.isPinned} className='top-6' />

      <div className={s.avatarWrapper}>
        {article.publicAuthor?.type === 'anonymous' && article.publicAuthor.avatar && (
          <Img
            src={article.publicAuthor.avatar}
            className={s.avatar}
            alt={article.publicAuthor.nickname ?? ''}
          />
        )}
        {author && (
          <Img
            src={author.avatar ?? ''}
            className={s.avatar}
            fallback={<ImgFallback user={author} />}
          />
        )}
      </div>
      <div className={s.main}>
        <Header article={article} viewerState={viewerState} />
        <Body article={article} stats={stats} ticketProgress={viewModel.ticketProgress} />
      </div>

      <div className={s.upvoteWrapper}>
        <Upvote
          type={UPVOTE_LAYOUT.POST_MINIMAL}
          count={count}
          viewerHasUpvoted={isUpvoted}
          error={error}
          onAction={() => toggle()}
        />
      </div>
    </div>
  )
}

export default DigestView
