import * as Icon from '@groupher/icons/site'

import { cn } from '~/css'

import useSalon from './salon'
import type { TPreviewProps } from './spec'

export default function ClassicPreview({ isActive, compact }: TPreviewProps) {
  const s = useSalon({ compact })

  return (
    <div className={s.block({ state: isActive ? 'active' : 'idle' })}>
      <div className={s.frame}>
        <div className={s.topRow}>
          <div className={s.header}>
            <div className={cn(s.barBase, s.metaBar)} />
            <div className={cn(s.barBase, s.titleBar)} />
            <div className={cn(s.barBase, s.bodyWide)} />
          </div>
          <Icon.ChatCircle className={s.commentIcon} />
        </div>

        <div className={s.footer}>
          <div className={s.footerLeft}>
            <Icon.ArrowFatUp className={s.upvoteIcon} />
            <div className={cn(s.barBase, s.scoreBar)} />
            <div className={cn(s.barBase, s.noteBar)} />
          </div>
        </div>
      </div>
    </div>
  )
}
