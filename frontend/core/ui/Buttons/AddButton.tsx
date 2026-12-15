/*
 *
 * ArrowButtons
 *
 */

import EditSVG from '@groupher/icons/site/Edit'
import PlusSVG from '@groupher/icons/site/Plus'
import { type FC, memo, type ReactNode } from 'react'

import type { TSpace } from '~/spec'

import useSalon from './salon/add_button'

type TProps = {
  children?: ReactNode
  onClick?: () => void
  dimWhenIdle?: boolean
  disabled?: boolean
  withIcon?: boolean
  icon?: 'adder' | 'edit'
} & TSpace

const AddButton: FC<TProps> = ({
  children = '添加',
  onClick = console.log,
  dimWhenIdle = false,
  disabled = false,
  withIcon = true,
  icon = 'adder',
  ...spacing
}) => {
  const s = useSalon({ dimWhenIdle, disabled, ...spacing })

  return (
    <button type='button' className={s.wrapper} disabled={disabled} onClick={() => onClick()}>
      {withIcon && icon === 'adder' && <PlusSVG className={s.icon} />}
      {withIcon && icon === 'edit' && <EditSVG className={s.icon} />}
      <div className={s.text}>{children}</div>
    </button>
  )
}

export default memo(AddButton)
