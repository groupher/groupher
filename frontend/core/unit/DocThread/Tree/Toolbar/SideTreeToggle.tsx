import * as Icon from '@groupher/icons/site'
import type { FC } from 'react'

import { DOC_PUBLIC_TREE_LABEL } from '../constant'
import useSalon from './salon/side_tree_toggle'

type TProps = {
  onToggle: () => void
}

const SideTreeToggle: FC<TProps> = ({ onToggle }) => {
  const s = useSalon()

  return (
    <button
      type='button'
      className={s.button}
      aria-label={DOC_PUBLIC_TREE_LABEL.hideTree}
      title={DOC_PUBLIC_TREE_LABEL.hideTree}
      onClick={onToggle}
    >
      <Icon.SidebarSimple className={s.icon} />
    </button>
  )
}

export default SideTreeToggle
