import LightSVG from '@groupher/icons/artwork/ColorLight'
import ArchivedSVG from '@groupher/icons/site/Archive'
import ArrowSVG from '@groupher/icons/site/CaretLeft'
import DeleteSVG from '@groupher/icons/site/Delete'
import EditSVG from '@groupher/icons/site/Edit'
import MergeSVG from '@groupher/icons/site/GitMerge'
import HashTagBoldSVG from '@groupher/icons/site/Hash'
import SlugSVG from '@groupher/icons/site/LinkSimple'
import LockSVG from '@groupher/icons/site/Lock'
import PinSVG from '@groupher/icons/site/PushPin'
import WipSVG from '@groupher/icons/site/TaskInProgress'

import useTrans from '~/hooks/useTrans'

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
