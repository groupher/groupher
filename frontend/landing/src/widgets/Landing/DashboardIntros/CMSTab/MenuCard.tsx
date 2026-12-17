import LightSVG from '@groupher/icons/artwork/ColorLight'
import * as Icon from '@groupher/icons/site'

import useTrans from '~/hooks/useTrans'

import useSalon, { cn } from '../../salon/dashboard_intros/cms_tab/menu_card'

export default function MenuCard() {
  const { t } = useTrans()
  const s = useSalon()

  return (
    <div className={s.wrapper}>
      <div className={s.menuItem}>
        <Icon.Edit className={s.icon} />
        <div className={s.menuTitle}>{t('landing.dashboard.post.demo.editTitle')}</div>
        <div className='grow' />
        <Icon.CaretLeft className={cn(s.icon, 'rotate-180')} />
      </div>

      <div className={s.menuItem}>
        <Icon.LinkSimple className={s.icon} />
        <div className={s.menuTitle}>{t('landing.dashboard.post.demo.setSlug')}</div>
        <div className='grow' />
        <Icon.CaretLeft className={cn(s.icon, 'rotate-180')} />
      </div>
      <div className={s.divider} />
      <div className={s.menuItem}>
        <LightSVG className={s.icon} />
        <div className={s.menuTitle}>{t('landing.dashboard.post.demo.request')}</div>
        <div className='grow' />
        <Icon.CaretLeft className={cn(s.icon, 'rotate-180')} />
      </div>

      <div className={s.menuItem}>
        <Icon.TaskInProgress className={s.icon} />
        <div className={s.menuTitle}>{t('article.status.wip')}</div>
        <div className='grow' />
        <Icon.CaretLeft className={cn(s.icon, 'rotate-180')} />
      </div>

      <div className={s.menuItem}>
        <Icon.Hash className={s.tagIcon} />
        <div className={s.menuTitle}>{t('landing.dashboard.post.demo.tags')}</div>
        <div className='grow' />
        <Icon.CaretLeft className={cn(s.icon, 'rotate-180')} />
      </div>

      <div className={s.divider} />

      <div className={s.menuItem}>
        <Icon.PushPin className={s.icon} />
        <div className={s.menuTitle}>{t('landing.dashboard.post.demo.pin')}</div>
      </div>

      <div className={s.menuItem}>
        <Icon.Lock className={s.icon} />
        <div className={s.menuTitle}>{t('landing.dashboard.post.demo.closeComments')}</div>
      </div>
      <div className={s.menuItem}>
        <Icon.GitMerge className={s.icon} />
        <div className={s.menuTitle}>{t('landing.dashboard.post.demo.merge')}</div>
        <div className='grow' />
        <Icon.CaretLeft className={s.icon} />
      </div>
      <div className={s.menuItem}>
        <Icon.Archive className={s.icon} />
        <div className={s.menuTitle}>{t('landing.dashboard.post.demo.archive')}</div>
      </div>
      <div className={s.menuItem}>
        <Icon.Delete className={s.icon} />
        {t('landing.dashboard.post.demo.delete')}
      </div>
    </div>
  )
}
