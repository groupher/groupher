import ArchivedSVG from '@groupher/icons/site/Archive'
import NoticeSVG from '@groupher/icons/site/BellSimple'
import InfoSVG from '@groupher/icons/site/Info'
import LockSVG from '@groupher/icons/site/Lock'
import type { FC } from 'react'

import { TYPE } from './constant'
import useSalon, { cn } from './salon/icon'
import type { TType } from './spec'

type TProps = {
  type: TType
}

const Icon: FC<TProps> = ({ type }) => {
  const s = useSalon()

  switch (type) {
    case TYPE.ARCHIVED: {
      return <ArchivedSVG className={cn(s.icon, s.lock)} />
    }
    case TYPE.LOCK: {
      return <LockSVG className={cn(s.icon, s.lock)} />
    }
    case TYPE.INFO: {
      return <InfoSVG className={s.icon} />
    }
    default: {
      return <NoticeSVG className={cn(s.icon, s.lock)} />
    }
  }
}

export default Icon
