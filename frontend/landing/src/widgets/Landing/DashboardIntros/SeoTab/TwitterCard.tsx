import XSVG from '@groupher/icons/logos/X'
import TwMarkSVG from '@groupher/icons/site/Bookmark'
import ViewSVG from '@groupher/icons/site/Browsers'
import CommentSVG from '@groupher/icons/site/ChatCircle'
import HeartSVG from '@groupher/icons/site/Heart'
import RetweetSVG from '@groupher/icons/site/Repeat'

import useTrans from '~/hooks/useTrans'

import useSalon, { cn } from '../../salon/dashboard_intros/seo_tab/twitter_card'

export default function TwitterCard() {
  const { t } = useTrans()
  const s = useSalon()

  return (
    <div className={s.wrapper}>
      <div className={s.card}>
        <div className={s.cover}>
          <XSVG className={s.xLogo} />
        </div>
        <div className={s.content}>
          <div className={s.url}>https://motuojie.com</div>
          <div className={s.title}>{t('landing.dashboard.seo.demo.name')}</div>
          <div className={s.url}>{t('landing.dashboard.seo.demo.teaser')}</div>
        </div>
      </div>
      <div className={s.footer}>
        <CommentSVG className={s.icon} />
        <div className={s.count}>12</div>
        <div className='mr-9' />
        <HeartSVG className={cn(s.icon, s.fillRed)} />
        <div className={s.count}>29</div>
        <div className='mr-9' />
        <RetweetSVG className={s.icon} />
        <div className={s.count}>8</div>
        <div className='mr-9' />
        <ViewSVG className={s.icon} />
        <div className={s.count}>248</div>
        <div className='mr-9' />
        <TwMarkSVG className={cn(s.icon, s.fillBlue)} />
      </div>
    </div>
  )
}
