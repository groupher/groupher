import { useState } from 'react'

import useTrans from '~/hooks/useTrans'

import useSalon from '../../salon/dashboard_intros/admins_tab'
import Admins from './Admins'
import ContentCard from './ContentCard'

export default function AdminsTab() {
  const { t } = useTrans()
  const s = useSalon()
  const [userHover, setUserHover] = useState([false, true, false])

  return (
    <div className={s.wrapper}>
      <Admins
        onHover={(hover) => {
          if (!hover[0] && !hover[1] && !hover[2]) return setUserHover([false, true, false])
          setUserHover(hover)
        }}
        userHover={userHover}
      />
      <ContentCard userHover={userHover} />
      <div className={s.notes}>
        <span className={s.highlight}>ABAC</span>
        {t('landing.dashboard.admins.demo.policy')}
      </div>
    </div>
  )
}
