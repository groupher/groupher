import * as Logo from '@groupher/icons/logos'
import * as Icon from '@groupher/icons/site'
import type { FC } from 'react'

import useSalon, { cn } from '../../salon/battery_bento/mobile_first/blocks'

type TProps = {
  hovering: boolean
}

const Blocks: FC<TProps> = ({ hovering }) => {
  const s = useSalon()

  return (
    <div className={s.wrapper}>
      <div className={cn(s.block, hovering && 'rotate-180')} />
      <div className={cn(s.block, s.blockSolid)}>
        <Icon.QrCode className={cn(s.featureIcon, 'size-5')} />
      </div>
      <div className={cn(s.block, s.blockSolid)}>
        <Logo.X className={s.featureIcon} />
      </div>
      <div className={cn(s.block, s.blockSolid)}>
        <Logo.WeChat className={s.featureIcon} />
      </div>
      <div className={cn(s.block, hovering && 'rotate-180')} />
      <div className={cn(s.block, hovering && 'rotate-180')} />
      <div className={cn(s.block, hovering && 'rotate-180')} />
      <div className={cn(s.block, s.blockSolid)}>
        <Icon.Share className={s.featureIcon} />
      </div>
      <div className={cn(s.block, hovering && 'rotate-180')} />
    </div>
  )
}

export default Blocks
