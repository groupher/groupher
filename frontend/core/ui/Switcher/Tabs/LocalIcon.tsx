import TadaSVG from '@groupher/icons/artwork/TadaRaw'
import ArrowSVG from '@groupher/icons/site/ArrowUpRight'
import GuideSVG from '@groupher/icons/site/Book'
import DiscussSVG from '@groupher/icons/site/Discussion'
import InfoSVG from '@groupher/icons/site/Info'
import KanbanSVG from '@groupher/icons/site/Kanban'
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
      return <DiscussSVG className={className} />
    }

    case THREAD.KANBAN: {
      return <KanbanSVG className={cn(className, 'rotate-180')} />
    }

    case THREAD.DOC: {
      return <GuideSVG className={className} />
    }

    case THREAD.CHANGELOG: {
      return <TadaSVG className={className} />
    }

    case THREAD.ABOUT: {
      return <InfoSVG className={className} />
    }

    default: {
      return <ArrowSVG className={className} />
    }
  }
}

export default TabIcon
