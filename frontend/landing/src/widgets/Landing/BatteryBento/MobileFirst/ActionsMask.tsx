import * as Icon from '@groupher/icons/site'
import type { FC } from 'react'

import useSalon, { cn } from '../../salon/battery_bento/mobile_first/action_mask'

type TProps = {
  hovering: boolean
}

const ActionsMask: FC<TProps> = ({ hovering }) => {
  const s = useSalon()

  return (
    <div className={cn(s.wrapper, !hovering ? '-bottom-24' : '-bottom-1')}>
      <div className={s.top}>
        <div className={s.actionBlock}>
          <Icon.ArrowFatUp className={cn(s.icon, 'size-5 brightness-90', s.fillOrange)} />
        </div>
        <div className={s.actionBlock}>
          <Icon.ChatCircle className={s.icon} />
        </div>
        <div className={s.actionBlock}>
          <Icon.Share className={s.icon} />
        </div>
      </div>
      <div className={s.bottomActions}>
        <div className={s.menuItem}>
          <Icon.Archive className={s.icon} />
          <div className={cn(s.bar, 'w-12')} />
        </div>
        <div className={s.menuItem}>
          <Icon.Delete className={s.icon} />
          <div className={s.bar} />
        </div>
      </div>
    </div>
  )
}

export default ActionsMask
