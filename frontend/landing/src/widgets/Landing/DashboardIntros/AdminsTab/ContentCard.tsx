import FingerPrintSVG from '@groupher/icons/landing/FingerPrintDuo'
import type { FC } from 'react'

import useSalon from '../../salon/dashboard_intros/admins_tab/content_card'
import PermissionItems from './PermissionItems'

type TProps = {
  userHover: boolean[]
}

const ContentCard: FC<TProps> = ({ userHover }) => {
  const s = useSalon()

  return (
    <div className={s.wrapper}>
      <div className={s.inner}>
        <div className={s.bar} />
        <FingerPrintSVG className={s.printIcon} />
        <PermissionItems userHover={userHover} />
      </div>
    </div>
  )
}

export default ContentCard
