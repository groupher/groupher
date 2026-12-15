import * as Logo from '@groupher/icons/logos'
import * as Icon from '@groupher/icons/site'

import useTrans from '~/hooks/useTrans'

import useSalon, { cn } from '../../salon/dashboard_intros/seo_tab/twitter_card'

export default function TwitterCard() {
  const { t } = useTrans()
  const s = useSalon()

  return (
    <div className={s.wrapper}>
      <div className={s.card}>
        <div className={s.cover}>
          <Logo.X className={s.xLogo} />
        </div>
        <div className={s.content}>
          <div className={s.url}>https://motuojie.com</div>
          <div className={s.title}>{t('landing.dashboard.seo.demo.name')}</div>
          <div className={s.url}>{t('landing.dashboard.seo.demo.teaser')}</div>
        </div>
      </div>
      <div className={s.footer}>
        <Icon.ChatCircle className={s.icon} />
        <div className={s.count}>12</div>
        <div className='mr-9' />
        <Icon.Heart className={cn(s.icon, s.fillRed)} />
        <div className={s.count}>29</div>
        <div className='mr-9' />
        <Icon.Repeat className={s.icon} />
        <div className={s.count}>8</div>
        <div className='mr-9' />
        <Icon.Browsers className={s.icon} />
        <div className={s.count}>248</div>
        <div className='mr-9' />
        <Icon.Bookmark className={cn(s.icon, s.fillBlue)} />
      </div>
    </div>
  )
}
