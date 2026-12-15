import HashTagSVG from '@groupher/icons/site/Hash'

import useTrans from '~/hooks/useTrans'

import useSalon, { cn } from '../../salon/dashboard_intros/tags_tab/sidebar'

export default function Sidebar() {
  const { t } = useTrans()
  const s = useSalon()

  return (
    <div className={s.wrapper}>
      <div className={cn(s.bar, 'top-1.5 left-0')} />
      <div className={cn(s.bar, 'top-5 left-0 w-12 opacity-10')} />
      <div className={cn(s.bar, 'top-56 left-0 w-12 opacity-10')} />

      <div className={s.tag}>
        <HashTagSVG className={s.icon} />
        <div className={s.title}>iOS</div>
      </div>

      <div className={s.tag}>
        <HashTagSVG className={s.icon} />
        <div className={s.title}>Web</div>
      </div>

      <div className={cn(s.tag, 'opacity-100')}>
        <HashTagSVG className={cn(s.icon, s.fillGreen)} />
        <div className={cn(s.title, 'bold-sm')}>Android</div>
      </div>

      <div className={s.tag}>
        <HashTagSVG className={s.icon} />
        <div className={s.title}>{t('landing.dashboard.tags.demo.editor')}</div>
      </div>

      <div className={s.tag}>
        <HashTagSVG className={s.icon} />
        <div className={s.title}>{t('landing.dashboard.tags.demo.security')}</div>
      </div>

      <div className={s.tag}>
        <HashTagSVG className={s.icon} />
        <div className={s.title}>{t('landing.dashboard.tags.demo.deployment')}</div>
      </div>
    </div>
  )
}
