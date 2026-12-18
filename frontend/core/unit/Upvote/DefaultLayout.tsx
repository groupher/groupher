/*
 *
 * Upvote
 *
 */
import { type FC, Fragment } from 'react'

import type { TUser } from '~/spec'
import AnimatedCount from '~/ui/AnimatedCount'
import Facepile from '~/ui/Facepile'

import useSalon from './salon/default_layout'
import UpvoteBtn from './UpvoteBtn'
import useUpvote from './useUpvote'

type TProps = {
  testid?: string
  count?: number
  alias?: string
  viewerHasUpvoted?: boolean
  avatarList?: TUser[]
  noLazyLoad?: boolean
  onAction?: (viewerHasUpvoted: boolean) => void
}

const EMPTY_AVATAR_LIST: TUser[] = []

const Upvote: FC<TProps> = ({
  testid = 'upvote',
  count = 4,
  alias = '参与了投票',
  viewerHasUpvoted = false,
  onAction = console.log,
  avatarList = EMPTY_AVATAR_LIST,
  noLazyLoad = false,
}) => {
  const s = useSalon({ viewerHasUpvoted })

  const { handleUpvote } = useUpvote({ viewerHasUpvoted, onAction })

  const noOne = count === 0
  const names = !noOne ? avatarList.map((user) => user.nickname).slice(0, 4) : []

  return (
    <div className={s.wrapper} data-testid={testid}>
      <button
        aria-pressed={viewerHasUpvoted}
        type='button'
        className={s.button}
        onClick={handleUpvote}
      >
        <UpvoteBtn viewerHasUpvoted={viewerHasUpvoted} count={count} />
        <AnimatedCount count={count} active={viewerHasUpvoted} size='large' left={2} />
      </button>
      {!noOne && (
        <div className={s.digest}>
          <Facepile
            users={avatarList}
            showMore={false}
            noLazyLoad={noLazyLoad}
            left={-4}
            bottom={3}
            top={3}
          />
          <div className={s.note}>
            {names.map((name, index) => (
              <Fragment key={name}>
                <div className={s.user}>{name}</div>
                {index !== names.length - 1 ? <>，</> : <>&nbsp;</>}
              </Fragment>
            ))}
            {alias}
          </div>
        </div>
      )}
    </div>
  )
}

export default Upvote
