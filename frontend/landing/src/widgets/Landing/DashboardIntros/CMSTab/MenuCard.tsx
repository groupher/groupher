import useTrans from '~/hooks/useTrans'
import ArchivedSVG from '~/icons/Archived'
import ArrowSVG from '~/icons/ArrowSimple'
import LightSVG from '~/icons/ColorLight'
import EditSVG from '~/icons/EditPen'
import WipSVG from '~/icons/GtdWip'
import HashTagBoldSVG from '~/icons/HashTag'
import LockSVG from '~/icons/LockLight'
import MergeSVG from '~/icons/Merge'
import PinSVG from '~/icons/Pin'
import SlugSVG from '~/icons/Slug'
import DeleteSVG from '~/icons/Trash'

import useSalon, { cn } from '../../salon/dashboard_intros/cms_tab/menu_card'

export default function MenuCard() {
  const { t } = useTrans()
  const s = useSalon()

  return (
    <div className={s.wrapper}>
      <div className={s.menuItem}>
        <EditSVG className={s.icon} />
        <div className={s.menuTitle}>{t('landing.dashboard.post.demo.editTitle')}</div>
        <div className='grow' />
        <ArrowSVG className={cn(s.icon, 'rotate-180')} />
      </div>

      <div className={s.menuItem}>
        <SlugSVG className={s.icon} />
        <div className={s.menuTitle}>{t('landing.dashboard.post.demo.setSlug')}</div>
        <div className='grow' />
        <ArrowSVG className={cn(s.icon, 'rotate-180')} />
      </div>
      <div className={s.divider} />
      <div className={s.menuItem}>
        <LightSVG className={s.icon} />
        <div className={s.menuTitle}>{t('landing.dashboard.post.demo.request')}</div>
        <div className='grow' />
        <ArrowSVG className={cn(s.icon, 'rotate-180')} />
      </div>

      <div className={s.menuItem}>
        <WipSVG className={s.icon} />
        <div className={s.menuTitle}>{t('article.status.wip')}</div>
        <div className='grow' />
        <ArrowSVG className={cn(s.icon, 'rotate-180')} />
      </div>

      <div className={s.menuItem}>
        <HashTagBoldSVG className={s.tagIcon} />
        <div className={s.menuTitle}>{t('landing.dashboard.post.demo.tags')}</div>
        <div className='grow' />
        <ArrowSVG className={cn(s.icon, 'rotate-180')} />
      </div>

      <div className={s.divider} />

      <div className={s.menuItem}>
        <PinSVG className={s.icon} />
        <div className={s.menuTitle}>{t('landing.dashboard.post.demo.pin')}</div>
      </div>

      <div className={s.menuItem}>
        <LockSVG className={s.icon} />
        <div className={s.menuTitle}>{t('landing.dashboard.post.demo.closeComments')}</div>
      </div>
      <div className={s.menuItem}>
        <MergeSVG className={s.icon} />
        <div className={s.menuTitle}>{t('landing.dashboard.post.demo.merge')}</div>
        <div className='grow' />
        <ArrowSVG className={s.icon} />
      </div>
      <div className={s.menuItem}>
        <ArchivedSVG className={s.icon} />
        <div className={s.menuTitle}>{t('landing.dashboard.post.demo.archive')}</div>
      </div>
      <div className={s.menuItem}>
        <DeleteSVG className={s.icon} />
        {t('landing.dashboard.post.demo.delete')}
      </div>
    </div>
  )
}
