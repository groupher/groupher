import * as Icon from '@groupher/icons/site'

import { cn } from '~/css'

import useSalon from './salon/item_card_layout'

type TProps = {
  isActive: boolean
}

export default function FullCardPreview({ isActive }: TProps) {
  const s = useSalon()

  return (
    <div
      className={cn('g-appearance-full-card', s.fullBlock, isActive && s.fullBlockActive)}
      data-state={isActive ? 'active' : 'idle'}
    >
      <div className={s.frame}>
        <div className={s.header}>
          <div className={cn(s.barBase, s.titleBar)} />
          <div className={s.headerRow}>
            <div className={cn(s.barBase, s.bodyBar)} />
            <div className={cn(s.barBase, s.sideBar)} />
          </div>
        </div>

        <div className={s.footer}>
          <div className={s.footerLeft}>
            <Icon.ArrowFatUp className={s.icon} />
            <div className={s.avatarList}>
              <div className={s.userAvatar} />
              <div className={cn(s.userAvatar, 'opacity-30')} />
              <div className={cn(s.userAvatar, 'opacity-20')} />
            </div>
          </div>

          <div className={s.footerRight}>
            <Icon.ChatCircle className={s.commentIcon} />
            <div className={cn(s.barBase, s.tinyMetric)} />
          </div>
        </div>
      </div>
    </div>
  )
}
