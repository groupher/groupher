import * as Icon from '@groupher/icons/site'
import type { FC } from 'react'

import useSalon from './salon/tag_label'

type TProps = {
  label: string
  active: boolean
  onClick: () => void
}

const TagLabel: FC<TProps> = ({ label, active, onClick }) => {
  const s = useSalon({ active })

  return (
    <button type='button' className={s.wrapper} aria-pressed={active} onClick={onClick}>
      {active && (
        <span className={s.activeSign}>
          <Icon.Check className={s.checkIcon} />
        </span>
      )}
      {label}
    </button>
  )
}

export default TagLabel
