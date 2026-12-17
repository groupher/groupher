import * as Icon from '@groupher/icons/site'
import type { ReactNode } from 'react'

import useSalon, { cn } from './salon'

type TProps = {
  children: ReactNode
  active: boolean
  ariaLabel: string
  className?: string
  contentClassName?: string
  disabled?: boolean
  isCircle?: boolean
  onClick: () => void
}

export default function SelectableCard({
  children,
  active,
  ariaLabel,
  className,
  contentClassName,
  disabled = false,
  isCircle = false,
  onClick,
}: TProps) {
  const s = useSalon({ active, disabled, isCircle })

  return (
    <button
      type='button'
      className={cn(s.wrapper, className)}
      aria-label={ariaLabel}
      aria-pressed={active}
      disabled={disabled}
      onClick={onClick}
    >
      {active && (
        <span className={s.activeSign}>
          <Icon.Check className={s.checkIcon} />
        </span>
      )}
      <span className={cn(s.content, contentClassName)}>{children}</span>
    </button>
  )
}
