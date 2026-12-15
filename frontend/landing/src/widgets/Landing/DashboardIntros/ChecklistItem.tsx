import CheckSVG from '@groupher/icons/site/CheckCircle'
import type { FC } from 'react'

import type { TColor } from '~/spec'

import useSalon from '../salon/dashboard_intros/checklist_item'

type TProps = {
  text: string
} & TColor

const ChecklistItem: FC<TProps> = ({ text, color }) => {
  const s = useSalon({ color })

  return (
    <li className={s.wrapper}>
      <CheckSVG className={s.icon} />
      <div className={s.text}>{text}</div>
    </li>
  )
}

export default ChecklistItem
