/* oxlint-disable react/button-has-type */
// The shared type prop is restricted to the three valid native button types below.
import type { FC, ReactNode } from 'react'

import SIZE from '~/const/size'
import type { TColorName, TSizeTSM, TSpace } from '~/spec'
import LavaLampLoading from '~/ui/Loading/LavaLampLoading'

import useSalon, { cn } from './salon/button'

type TProps = {
  ariaLabel?: string
  ariaExpanded?: boolean
  ariaControls?: string
  children?: ReactNode
  className?: string

  // style flags
  red?: boolean
  ghost?: boolean
  soft?: boolean
  noBorder?: boolean
  iconOnly?: boolean
  noLeftRound?: boolean
  noRightRound?: boolean

  // sizing/layout
  size?: TSizeTSM
  width?: string

  space?: number | null
  spaceY?: number | null

  // color override
  color?: TColorName | null

  // behavior
  disabled?: boolean
  loading?: boolean
  onClick?: () => void
  type?: 'button' | 'submit' | 'reset'
} & TSpace

const Button: FC<TProps> = ({
  ariaLabel = undefined,
  ariaExpanded = undefined,
  ariaControls = undefined,
  children = 'button',
  className = '',

  red = false,
  ghost = false,
  soft = false,
  noBorder = false,
  iconOnly = false,
  noLeftRound = false,
  noRightRound = false,

  size = SIZE.MEDIUM,
  width = 'w-fit',

  space = null,
  spaceY = null,

  color = null,

  disabled = false,
  loading = false,
  onClick,
  type = 'button',
  ...spacing
}) => {
  const s = useSalon({
    red,
    ghost,
    soft,
    noBorder,
    iconOnly,
    noLeftRound,
    noRightRound,

    size,
    width,
    px: space,
    py: spaceY,

    color,

    disabled,
    loading,
    ...spacing,
  })

  if (loading) {
    return (
      <div className={cn(s.wrapper, className, 'rounded-xl bg-transparent')} aria-busy>
        <div className={cn(s.inner, 'bg-transparent')} style={s.innerStyle}>
          <div className={cn(s.children, 'invisible select-none')}>{children}</div>
          <div className='align-both abs-full'>
            <LavaLampLoading size='small' className='!h-3 !w-10 overflow-hidden' />
          </div>
        </div>
      </div>
    )
  }

  return (
    <button
      type={type}
      aria-expanded={ariaExpanded}
      aria-controls={ariaControls}
      className={cn(s.wrapper, className)}
      disabled={disabled}
      aria-label={ariaLabel}
      aria-disabled={disabled || loading}
      aria-busy={loading}
      onClick={(e) => {
        if (disabled || loading) {
          e.preventDefault()
          return
        }
        onClick?.()
      }}
    >
      <div className={s.inner} style={s.innerStyle}>
        <div className={s.children}>{children}</div>
      </div>
    </button>
  )
}

export default Button
