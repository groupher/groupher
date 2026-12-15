import ArrowSVG from '@groupher/icons/site/CaretLeft'
import type { ReactNode } from 'react'

import { cn } from '~/css'
import useWallpaper from '~/hooks/useWallpaper'

import Button from './Button'
import useSalon from './salon/border_button'

type TProps = {
  children: ReactNode
  space?: number
  className?: string
}

export default function BorderButton({ children, space = 2, className }: TProps) {
  const s = useSalon()
  const { background } = useWallpaper()

  return (
    <div className={s.wrapper}>
      <ArrowSVG className={s.arrow} />
      <div className={s.background} style={{ background }}>
        <Button space={space} className={cn(s.button, className)} noBorder>
          {children}
        </Button>
      </div>
    </div>
  )
}
