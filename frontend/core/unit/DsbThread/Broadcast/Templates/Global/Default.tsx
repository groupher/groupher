import * as Icon from '@groupher/icons/site'
import type { FC } from 'react'

import { BROADCAST_LAYOUT } from '~/const/layout'

import useBroadcast from '../../../logic/useBroadcast'
import useSalon, { cn } from '../../salon/templates/global/default'

type TProps = {
  onSelect?: () => void
}

const Default: FC<TProps> = ({ onSelect = null }) => {
  const s = useSalon()

  const { broadcastLayout, edit } = useBroadcast()
  const active = broadcastLayout === BROADCAST_LAYOUT.DEFAULT

  return (
    <button
      type='button'
      className={cn(s.wrapper, active && s.active)}
      onClick={() => {
        edit(BROADCAST_LAYOUT.DEFAULT, 'broadcastLayout')
        onSelect?.()
      }}
    >
      <div className={s.notifyBar}>
        <Icon.MegaphoneSimple className={s.icon} />
        <div className={cn(s.bar, 'w-32 ml-2')} />
        <div className='grow' />
        <div className={cn(s.bar, 'w-14 mr-1')} />
        <Icon.Close className={s.icon} />
      </div>
    </button>
  )
}

export default Default
