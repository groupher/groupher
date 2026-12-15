import TadaSVG from '@groupher/icons/artwork/TadaRaw'
import * as Icon from '@groupher/icons/site'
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
          <Icon.Discussion className={cn(s.icon, active && s.iconActive)} />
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
          <Icon.Kanban className={cn(s.icon, 'size-4 rotate-180', active && s.iconActive)} />
        </div>
      )
    }
    case THREAD.DOC: {
      return (
        <div className={s.wrapper}>
          <Icon.Book className={cn(s.icon, 'size-3.5', active && s.iconActive)} />
        </div>
      )
    }

    case THREAD.ABOUT: {
      return (
        <div className={s.wrapper}>
          <Icon.Info className={cn(s.icon, active && s.iconActive)} />
        </div>
      )
    }

    default: {
      return (
        <div className={s.wrapper}>
          <Icon.Info className={cn(s.icon, active && s.iconActive)} />
        </div>
      )
    }
  }
}

export default ThreadIcon
