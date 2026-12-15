import CheckSVG from '@groupher/icons/site/Check'
import UserBadge from '@groupher/icons/site/IdentificationBadge'
import type { FC } from 'react'

import { UPVOTE_LAYOUT } from '~/const/layout'
import useTrans from '~/hooks/useTrans'
import useCommentEmotion from '~/query/mutation/useCommentEmotion'
import useCommentUpvote from '~/query/mutation/useCommentUpvote'
import { authWarn } from '~/signal'
import type { TComment } from '~/spec'
import useAccount from '~/stores/account/hooks'
import EmotionSelector from '~/unit/EmotionSelector'
import Upvote from '~/unit/Upvote'

import { API_MODE } from '../constant'
import type { TAPIMode } from '../spec'
import Actions from './Actions'
import useSalon from './salon/footer'

type TProps = {
  data: TComment
  apiMode: TAPIMode
}

const Footer: FC<TProps> = ({ data, apiMode }) => {
  const s = useSalon()

  const { isLogin } = useAccount()
  const {
    count,
    isUpvoted,
    latestUsers,
    error: upvoteError,
    toggle: toggleUpvote,
  } = useCommentUpvote(data)
  const { emotions, error: emotionError, toggle: toggleEmotion } = useCommentEmotion(data)
  const { t } = useTrans()

  const { meta } = data
  const { isArticleAuthorUpvoted = false } = meta ?? {}

  const isSolution = data.isSolution
  const noExtraInfo = !isSolution && !isArticleAuthorUpvoted

  return (
    <div className={s.wrapper}>
      {!noExtraInfo && (
        <div className={s.extra}>
          {isSolution && (
            <span className={s.anwser}>
              <CheckSVG className={s.checkIcon} />
              {t('comment.footer.solution')}
            </span>
          )}

          {isArticleAuthorUpvoted && (
            <div className={s.authorUpvote}>
              <UserBadge className={s.upvoteIcon} />
              {t('comment.footer.author_upvoted')}
            </div>
          )}
          <div className='grow' />
        </div>
      )}

      <div className={s.main}>
        <Upvote
          left={1.5}
          type={UPVOTE_LAYOUT.COMMENT}
          count={count}
          avatarList={latestUsers}
          viewerHasUpvoted={isUpvoted}
          error={upvoteError}
          onAction={toggleUpvote}
        />

        <div className='mr-2.5' />

        <EmotionSelector
          emotions={emotions}
          error={emotionError}
          onAction={(name) => {
            if (!isLogin) return authWarn()
            toggleEmotion(name)
          }}
        />

        <div className='mr-2.5' />

        {apiMode === API_MODE.ARTICLE && <Actions data={data} />}

        <div className='grow' />
      </div>
    </div>
  )
}

export default Footer
