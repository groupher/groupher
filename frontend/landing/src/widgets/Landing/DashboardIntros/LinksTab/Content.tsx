import WechatSVG from '@groupher/icons/logos/WeChat'
import TwitterSVG from '@groupher/icons/logos/X'
import EditSVG from '@groupher/icons/site/Edit'

import useTrans from '~/hooks/useTrans'

import useSalon, { cn } from '../../salon/dashboard_intros/links_tab/content'

export default function Content() {
  const { t } = useTrans()
  const s = useSalon()

  return (
    <div className={s.wrapper}>
      <div className={s.ogPanel}>
        <div className={s.title}>{t('landing.dashboard.header.demo.logo')}</div>
        <div className={s.logo} />
        <div className={s.title}>{t('landing.dashboard.header.demo.name')}</div>
        <div className={s.desc}>Tiki-taka</div>
        <div className={s.title}>{t('landing.dashboard.header.demo.about')}</div>
        <div className={s.desc}>Visca Barca Visca Catalunya!</div>
        <div className={s.title}>{t('landing.dashboard.header.demo.social')}</div>

        <div className={cn(s.iconBox, 'top-52')}>
          <WechatSVG className={s.icon} />
        </div>
        <div className={cn(s.bar, 'top-52 left-8 mt-1')} />

        <div className={cn(s.iconBox, 'top-56 mt-2')}>
          <TwitterSVG className={s.icon} />
        </div>

        <div className={cn(s.bar, 'top-56 left-8 mt-3')} />
      </div>
      <div className={s.editBox}>
        <EditSVG className={s.editIcon} />
      </div>
      <div className={s.twPanel}>
        <div className={cn(s.title, 'mb-2')}>{t('landing.dashboard.header.demo.headerLinks')}</div>
        <div className={s.linkDesc}>{t('landing.dashboard.header.demo.playground')}</div>
        <div className={s.linkDesc}>{t('landing.static_footer.pricing')}</div>

        <div className={cn(s.bar, 'top-10 right-12')} />
        <div className={cn(s.bar, 'top-14 mt-1 right-12')} />

        <div className={cn(s.title, 'mt-5 mb-2')}>
          {t('landing.dashboard.header.demo.footerLinks')}
        </div>
        <div className={s.linkDesc}>{t('landing.dashboard.header.demo.messi')}</div>
        <div className={s.linkDesc}>{t('landing.dashboard.header.demo.xavi')}</div>
        <div className={s.linkDesc}>{t('landing.dashboard.header.demo.iniesta')}</div>
        <div className={s.linkDesc}>{t('landing.dashboard.header.demo.busquets')}</div>

        <div className={cn(s.bar, 'top-28 mt-1.5 right-12')} />
        <div className={cn(s.bar, 'top-36 right-12 -mt-0.5')} />

        <div className={cn(s.bar, 'top-44 right-10 -mt-3 w-12')} />
        <div className={cn(s.bar, 'top-48 right-12 -mt-1.5')} />

        <div className={cn(s.bar, 'top-56 right-10 -mt-1 w-28 opacity-10')} />
        <div className={cn(s.bar, 'top-60 right-10 -mt-1 w-28 opacity-5')} />
      </div>
    </div>
  )
}
