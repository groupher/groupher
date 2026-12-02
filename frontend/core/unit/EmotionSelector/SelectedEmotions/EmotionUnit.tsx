/*
 * EmojiSelector
 */

import { type FC, memo } from 'react'

import type { TEmotion, TEmotionType, TSimpleUser } from '~/spec'
import AnimatedCount from '~/ui/AnimatedCount'
import Tooltip from '~/ui/Tooltip'

import { getEmotionName } from '../helper'
import EmotionIcon from './EmotionIcon'
import useSalon from './salon/emotion_unit'
import UsersPanel from './UsersPanel'

type TProps = {
  item: TEmotion
  onAction?: (name: TEmotionType, hasReacted: boolean) => void
}

const EmotionUnit: FC<TProps> = ({ item, onAction }) => {
  const s = useSalon()

  const name = getEmotionName(item)
  const count = item.count || 0
  const users = (item.latestUsers || []) as TSimpleUser[]
  const hasReacted = Boolean(item.viewerHasReacted)

  return (
    <Tooltip
      content={<UsersPanel name={name} count={count} users={users} />}
      interactive={false}
      noPadding
    >
      <button
        type='button'
        className={s.wrapper}
        data-testid={`emotion-${name}`}
        onClick={() => onAction?.(name as TEmotionType, hasReacted)}
      >
        <EmotionIcon name={name} />
        <div className={s.count}>
          <AnimatedCount count={count} size='small' active={hasReacted} />
        </div>
      </button>
    </Tooltip>
  )
}

export default memo(EmotionUnit)
