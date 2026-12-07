import type { FC } from 'react'

import useTrans from '~/hooks/useTrans'
import type { TColorName } from '~/spec'

import useSalon, { cn } from '../../salon/dashboard_intros/layout_tab/banner_tab'

type TProps = {
  primaryColor: TColorName
}

const BannerTab: FC<TProps> = ({ primaryColor }) => {
  const { t } = useTrans()
  const s = useSalon({ color: primaryColor })

  return (
    <div className={s.wrapper}>
      <div className={s.itemsWrapper}>
        <div className={cn(s.item, s.itemActive)}>
          {t('landing.dashboard.appearance.demo.general')}
        </div>
        <div className={s.item}>{t('landing.dashboard.appearance.demo.theme')}</div>
        <div className={s.item}>{t('landing.articles.tab.post.title')}</div>
        <div className={s.item}>{t('landing.articles.tab.kanban.title')}</div>
        <div className={s.item}>{t('landing.articles.tab.changelog.title')}</div>
        <div className={s.item}>..</div>
      </div>
      <div className={s.divider} />
    </div>
  )
}

export default BannerTab
