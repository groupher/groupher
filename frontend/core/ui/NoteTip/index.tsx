/*
 *
 * NoteTip
 *
 */

import InfoSVG from '@groupher/icons/site/Info'
import type { FC, ReactNode } from 'react'

import { cn } from '~/css'
import type { TSpace, TTooltipPlacement } from '~/spec'
import Tooltip from '~/ui/Tooltip'

import useSalon from './salon'

type TProps = {
  className?: string
  children?: ReactNode
  offset?: [number, number]
  placement?: TTooltipPlacement
} & TSpace

const NoteTip: FC<TProps> = ({
  className = 'text-sm',
  children = 'note tip',
  offset = [-5, -5],
  placement = 'bottom',
  ...spacing
}) => {
  const s = useSalon({ ...spacing })

  return (
    <div className={cn(s.wrapper, className)}>
      <Tooltip
        placement={placement}
        content={<div className={s.note}>{children}</div>}
        offset={offset}
        noPadding
      >
        <InfoSVG className={s.infoIcon} />
      </Tooltip>
    </div>
  )
}

export default NoteTip
