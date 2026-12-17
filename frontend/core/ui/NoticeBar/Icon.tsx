import * as Icon from '@groupher/icons/site'
import type { FC } from 'react'

import { TYPE } from './constant'
import useSalon, { cn } from './salon/icon'
import type { TType } from './spec'

type TProps = {
  type: TType
}

const LocalIconGlyph: FC<TProps> = ({ type }) => {
  const s = useSalon()

  switch (type) {
    case TYPE.ARCHIVED: {
      return <Icon.Archive className={cn(s.icon, s.lock)} />
    }
    case TYPE.LOCK: {
      return <Icon.Lock className={cn(s.icon, s.lock)} />
    }
    case TYPE.INFO: {
      return <Icon.Info className={s.icon} />
    }
    default: {
      return <Icon.BellSimple className={cn(s.icon, s.lock)} />
    }
  }
}

export default LocalIconGlyph
