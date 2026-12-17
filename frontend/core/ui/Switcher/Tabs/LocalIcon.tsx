import TadaSVG from '@groupher/icons/artwork/TadaRaw'
import * as Icon from '@groupher/icons/site'
import type { FC } from 'react'

import { THREAD } from '~/const/thread'

import useSalon, { cn } from '../salon/tabs/local_icon'

type TProps = {
  slug: string
  active: boolean
  small?: boolean
}

const TabIcon: FC<TProps> = ({ slug, active, small = false }) => {
  const s = useSalon({ small })

  const className = cn(s.icon, active && s.active)

  switch (slug) {
    case THREAD.POST: {
      return <Icon.Discussion className={className} />
    }

    case THREAD.KANBAN: {
      return <Icon.Kanban className={cn(className, 'rotate-180')} />
    }

    case THREAD.DOC: {
      return <Icon.Book className={className} />
    }

    case THREAD.CHANGELOG: {
      return <TadaSVG className={className} />
    }

    case THREAD.ABOUT: {
      return <Icon.Info className={className} />
    }

    default: {
      return <Icon.ArrowUpRight className={className} />
    }
  }
}

export default TabIcon
