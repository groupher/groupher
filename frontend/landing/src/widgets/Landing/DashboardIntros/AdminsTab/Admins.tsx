import type { FC } from 'react'

import useTrans from '~/hooks/useTrans'
import Img from '~/Img'
import { mockUsers } from '~/mock'

import useSalon, { cn } from '../../salon/dashboard_intros/admins_tab/admins'
import { ACTIVE_ITMES } from './constant'

type TProps = {
  onHover: (state: boolean[]) => void
  userHover: boolean[]
}

const Admins: FC<TProps> = ({ onHover, userHover }) => {
  const { t } = useTrans()
  const s = useSalon()

  const users = mockUsers(4)
  const handleLeave = () => onHover([false, false, false])

  return (
    <div className={s.wrapper}>
      <div className={s.inner}>
        <div
          className={cn(s.item, userHover[0] && s.itemActive)}
          onPointerEnter={() => onHover([true, false, false])}
          onPointerLeave={handleLeave}
        >
          <Img src={users[0]?.avatar ?? ''} className={s.avatar} />
          <div className={s.intro}>
            <div className={s.nickname}>{t('landing.dashboard.admins.demo.user.0')}</div>
            <div className={s.rootLabel}>{t('landing.dashboard.admins.demo.root')}</div>
          </div>
        </div>

        <div
          className={cn(s.item, userHover[1] && s.itemActive)}
          onPointerEnter={() => onHover([false, true, false])}
          onPointerLeave={handleLeave}
        >
          <Img src={users[1]?.avatar ?? ''} className={s.avatar} />
          <div className={s.intro}>
            <div className={s.nickname}>{t('landing.dashboard.admins.demo.user.1')}</div>
            <div className={s.desc}>
              <span className={s.num}>{ACTIVE_ITMES.user2.length}</span>{' '}
              {t('landing.dashboard.admins.demo.permissions')}
            </div>
          </div>
        </div>

        <div
          className={cn(s.item, userHover[2] && s.itemActive)}
          onPointerEnter={() => onHover([false, false, true])}
          onPointerLeave={handleLeave}
        >
          <Img src={users[2]?.avatar ?? ''} className={s.avatar} />
          <div className={s.intro}>
            <div className={s.nickname}>{t('landing.dashboard.admins.demo.user.2')}</div>
            <div className={s.desc}>
              <span className={s.num}>{ACTIVE_ITMES.user3.length}</span>{' '}
              {t('landing.dashboard.admins.demo.permissions')}
            </div>
          </div>
        </div>
      </div>
    </div>
  )
}

export default Admins
