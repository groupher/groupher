/*
 *
 * Upvote
 *
 */

import * as Icon from '@groupher/icons/site'
import { type FC, memo } from 'react'

import type { TUpvoteLayout } from '~/spec'

import useSalon from './salon/upvote_btn'

type TProps = {
  type?: TUpvoteLayout
  viewerHasUpvoted?: boolean
  count?: number
}

const UpvoteBtn: FC<TProps> = ({
  type: _type = 'default',
  viewerHasUpvoted = false,
  count: _count = 0,
}) => {
  const s = useSalon({ viewerHasUpvoted })

  return (
    <div className={s.wrapper}>
      <div className={s.inner}>
        <Icon.ArrowFatUp className={s.upIcon} />
      </div>
    </div>
  )
}

export default memo(UpvoteBtn)
