import HashTagSVG from '@groupher/icons/site/Hash'

import useTrans from '~/hooks/useTrans'

import useSalon from '../../salon/dashboard_intros/tags_tab/tag_barnner'

export default function TagBanner() {
  const { t } = useTrans()
  const s = useSalon()

  return (
    <div className={s.wrapper}>
      <div className={s.header}>
        <HashTagSVG className={s.hashIcon} />
        <div className={s.title}>{t('landing.dashboard.tags.demo.showcase')}</div>
      </div>
      <div className={s.desc}>{t('landing.dashboard.tags.demo.showcaseDesc')}</div>
    </div>
  )
}
