import useTrans from '~/hooks/useTrans'

import useSalon from '../../salon/dashboard_intros/links_tab/header_card'

export default function HeaderCard() {
  const { t } = useTrans()
  const s = useSalon()

  return (
    <div className={s.wrapper}>
      <div className={s.title}>
        <div className={s.communityLogo} />
        Tiki-taka
      </div>
      <div className={s.links}>
        <div className={s.linkName}>{t('landing.articles.tab.post.title')}</div>
        <div className={s.linkName}>{t('landing.articles.tab.kanban.title')}</div>
        <div className={s.linkName}>{t('landing.articles.tab.changelog.title')}</div>
        <div className={s.linkName}>{t('landing.dashboard.header.demo.playground')}</div>
      </div>
      <div className={s.bar} />
    </div>
  )
}
