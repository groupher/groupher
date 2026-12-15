import WechatSVG from '@groupher/icons/logos/WeChat'
import TwitterSVG from '@groupher/icons/logos/X'

import useTrans from '~/hooks/useTrans'

import useSalon from '../../salon/dashboard_intros/links_tab/footer_card'

export default function FooterCard() {
  const { t } = useTrans()
  const s = useSalon()

  return (
    <div className={s.wrapper}>
      <div className={s.brand}>
        <div className={s.communityLogo} />
        <div className={s.title}>Tiki-taka</div>
        <div className={s.desc}>Visca Barca Visca Catalunya!</div>
        <div className={s.social}>
          <WechatSVG className={s.icon} />
          <TwitterSVG className={s.icon} />
        </div>
      </div>
      <div className={s.links}>
        <div className={s.linkTitle}>{t('landing.dashboard.header.demo.players')}</div>
        <div className={s.linkName}>{t('landing.dashboard.header.demo.messi')}</div>
        <div className={s.linkName}>{t('landing.dashboard.header.demo.xavi')}</div>
        <div className={s.linkName}>{t('landing.dashboard.header.demo.iniesta')}</div>
        <div className={s.linkName}>{t('landing.dashboard.header.demo.busquets')}</div>
      </div>
      <div className={s.links}>
        <div className={s.linkTitle}>{t('landing.dashboard.header.demo.trophies')}</div>
        <div className={s.linkName}>{t('landing.dashboard.header.demo.liga')}</div>
        <div className={s.linkName}>{t('landing.dashboard.header.demo.cup')}</div>
        <div className={s.linkName}>{t('landing.dashboard.header.demo.champions')}</div>
        <div className={s.linkName}>{t('landing.dashboard.header.demo.worldCup')}</div>
      </div>
      <div className={s.links}>
        <div className={s.linkTitle}>{t('landing.dashboard.header.demo.coaches')}</div>
        <div className={s.linkName}>{t('landing.dashboard.header.demo.guardiola')}</div>
        <div className={s.linkName}>{t('landing.dashboard.header.demo.cruyff')}</div>
      </div>
    </div>
  )
}
