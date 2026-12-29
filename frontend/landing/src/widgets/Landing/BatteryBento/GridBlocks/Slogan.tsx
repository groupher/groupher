import PointSVG from '@groupher/icons/landing/PointDuo'
import * as Icon from '@groupher/icons/site'

import useTrans from '~/hooks/useTrans'

import useSalon from '../../salon/battery_bento/grid_blocks/slogan'

export default function Slogan() {
  const { t } = useTrans()
  const s = useSalon()

  return (
    <>
      <div className={s.topping}>
        <Icon.PlugCharging className={s.plugIcon} />
        {t('landing.battery.details.label')}
      </div>
      <div className={s.main}>
        {t('landing.battery.details.intro')} <PointSVG className={s.pointIcon} />
      </div>
    </>
  )
}
