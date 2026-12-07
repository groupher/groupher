/*
 *
 * Upvote
 *
 */

import { type FC, memo } from 'react'

import { UPVOTE_LAYOUT } from '~/const/layout'
import type { TUser } from '~/spec'
import AnimatedCount from '~/ui/AnimatedCount'
import Facepile from '~/ui/Facepile'

import useSalon from './salon/comment_layout'
import UpvoteBtn from './UpvoteBtn'
import useUpvote from './useUpvote'

type TProps = {
  testid?: string
  count?: number
  avatarList?: TUser[]
  alias?: string
  viewerHasUpvoted?: boolean
  onAction?: (viewerHasUpvoted: boolean) => void
}

const Upvote: FC<TProps> = ({
  testid = 'upvote',
  alias = '赞同',
  avatarList,
  count = 0,
  viewerHasUpvoted = false,
  onAction = console.log,
}) => {
  const s = useSalon({ viewerHasUpvoted })
  const { handleUpvote } = useUpvote({ viewerHasUpvoted, onAction })

  return (
    <div className={s.wrapper} data-testid={testid}>
      <button type='button' className={s.button} onClick={handleUpvote}>
        <UpvoteBtn type={UPVOTE_LAYOUT.COMMENT} viewerHasUpvoted={viewerHasUpvoted} count={count} />
        <div className={s.alias}>{alias}</div>
        {count !== 0 && <AnimatedCount count={count} active={viewerHasUpvoted} size='medium' />}
      </button>
      {count > 0 && <Facepile users={avatarList} left={1} showMore={false} />}
    </div>
  )
}

export default memo(Upvote)
