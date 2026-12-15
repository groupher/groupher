import TadaSVG from '@groupher/icons/artwork/TadaRaw'
import GuideSVG from '@groupher/icons/site/Book'
import DiscussSVG from '@groupher/icons/site/Discussion'
import InfoSVG from '@groupher/icons/site/Info'
import KanbanSVG from '@groupher/icons/site/Kanban'
import type { FC } from 'react'

import { THREAD } from '~/const/thread'
import type { TActive, TThread } from '~/spec'

import useSalon, { cn } from '../salon/sidebar_layout/thread_icon'

type TProps = {
  thread: TThread
} & TActive

const ThreadIcon: FC<TProps> = ({ thread, active }) => {
  const s = useSalon()

  switch (thread) {
    case THREAD.POST: {
      return (
        <div className={s.wrapper}>
          <DiscussSVG className={cn(s.icon, active && s.iconActive)} />
        </div>
      )
    }
    case THREAD.CHANGELOG: {
      return (
        <div className={s.wrapper}>
          <TadaSVG className={cn(s.icon, active && s.iconActive)} />
        </div>
      )
    }
    case THREAD.KANBAN: {
      return (
        <div className={s.wrapper}>
          <KanbanSVG className={cn(s.icon, 'size-4 rotate-180', active && s.iconActive)} />
        </div>
      )
    }
    case THREAD.DOC: {
      return (
        <div className={s.wrapper}>
          <GuideSVG className={cn(s.icon, 'size-3.5', active && s.iconActive)} />
        </div>
      )
    }

    case THREAD.ABOUT: {
      return (
        <div className={s.wrapper}>
          <InfoSVG className={cn(s.icon, active && s.iconActive)} />
        </div>
      )
    }

    default: {
      return (
        <div className={s.wrapper}>
          <InfoSVG className={cn(s.icon, active && s.iconActive)} />
        </div>
      )
    }
  }
}

export default ThreadIcon
