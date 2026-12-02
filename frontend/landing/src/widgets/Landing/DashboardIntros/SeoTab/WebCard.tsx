import APP from '~/const/app'
import useTrans from '~/hooks/useTrans'
import Img from '~/Img'

import useSalon from '../../salon/dashboard_intros/seo_tab/web_card'

export default function WebCard() {
  const { t } = useTrans()
  const s = useSalon()

  return (
    <div className={s.wrapper}>
      <div className={s.url}>https://motojie.com</div>
      <div className={s.title}>{t('landing.dashboard.seo.demo.name')}</div>
      <div className={s.desc}>{t('landing.dashboard.seo.demo.description')}</div>

      <div className={s.footer}>
        <div className={s.logoBox}>
          <Img src={`/${APP.LANDING}/seo/google.png`} className={s.logo} />
        </div>
        <div className={s.logoBox}>
          <Img src={`/${APP.LANDING}/seo/baidu.png`} className={s.logo} />
        </div>
        <div className={s.logoBox}>
          <Img src={`/${APP.LANDING}/seo/ms.png`} className={s.logo} />
        </div>

        <div className={s.logoBox}>
          <Img src={`/${APP.LANDING}/seo/duck.png`} className={s.logo} />
        </div>
        <div className='grow' />

        <div className={s.hint}>OpenGraph</div>
      </div>
    </div>
  )
}
