import TimeSVG from '@groupher/icons/site/ListBullets'
import CategorySVG from '@groupher/icons/site/SquaresFour'
import WipSVG from '@groupher/icons/site/TaskInProgress'

import useTrans from '~/hooks/useTrans'

import useSalon, { cn } from '../../salon/dashboard_intros/cms_tab/tabs'

export default function Tabs() {
  const { t } = useTrans()
  const s = useSalon()

  return (
    <div className={s.wrapper}>
      <div className={s.postItemWrapper}>
        <div className={s.postItem}>{t('landing.articles.tab.post.title')}</div>
      </div>
      <div className={cn(s.item, '-top-1 left-24')}>{t('landing.articles.tab.kanban.title')}</div>
      <div className={cn(s.item, '-top-0.5 left-40 ml-2 z-10')}>
        {t('landing.articles.tab.changelog.title')}
      </div>
      <div className={cn(s.item, '-top-0.5 left-56 ml-3 z-0')}>
        {t('landing.articles.tab.doc.title')}
      </div>
      <div className={cn(s.item, 'top-0 left-72 ml-2 -z-10')}>
        {t('landing.dashboard.post.demo.members')}
      </div>

      <div className={s.bottomItem}>
        <div className={s.bottomGradient} />
        <TimeSVG className={s.icon} />
        <div className={s.title}>{t('landing.dashboard.post.demo.week')}</div>
        <div className='mr-2.5' />
        <CategorySVG className={s.icon} />
        <div className={s.title}>{t('landing.dashboard.post.demo.request')}</div>
        <div className='mr-2.5' />
        <WipSVG className={s.icon} />
        <div className={s.title}>{t('article.status.wip')}</div>
        <div className='grow' />
        <div className={s.title}>1 / 9</div>
      </div>
    </div>
  )
}
