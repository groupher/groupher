import * as Icon from '@groupher/icons/site'
import type { FC } from 'react'

import { DOC_PUBLIC_TREE_LABEL } from '../constant'
import useSalon from './salon/group_toggle'

type TProps = {
  collapsed: boolean
  onToggle: () => void
}

const GroupToggle: FC<TProps> = ({ collapsed, onToggle }) => {
  const s = useSalon()
  const ToggleIcon = collapsed ? Icon.CaretUpDown : Icon.CaretDownUp
  const label = collapsed
    ? DOC_PUBLIC_TREE_LABEL.expandGroups
    : DOC_PUBLIC_TREE_LABEL.collapseGroups

  return (
    <button type='button' className={s.button} aria-label={label} title={label} onClick={onToggle}>
      <ToggleIcon className={s.icon} />
    </button>
  )
}

export default GroupToggle
