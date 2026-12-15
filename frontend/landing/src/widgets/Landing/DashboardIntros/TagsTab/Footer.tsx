import OptionArrowSVG from '@groupher/icons/site/CaretUpDown'
import HashTagSVG from '@groupher/icons/site/Hash'
import ClipSVG from '@groupher/icons/site/Paperclip'

import useTrans from '~/hooks/useTrans'

import useSalon from '../../salon/dashboard_intros/tags_tab/footer'

export default function Footer() {
  const { t } = useTrans()
  const s = useSalon()

  return (
    <div className={s.wrapper}>
      <div className={s.inner}>
        <ClipSVG className={s.clipIcon} />
        <div className={s.left}>
          <div className={s.item}>
            <div className={s.label}>{t('landing.dashboard.tags.demo.color')}</div>
            <div className={s.colorDot} />
          </div>
          <div className={s.item}>
            <div className={s.label}>{t('landing.dashboard.tags.demo.style')}</div>
            <div className='row-center'>
              <HashTagSVG className={s.hashTagIcon} />
              <div className={s.slash}>/</div>
              <div className={s.dotTag} />
            </div>
          </div>
          <div className={s.item}>
            <div className={s.label}>{t('landing.dashboard.tags.demo.name')}</div>
            <div className={s.value}>{t('landing.dashboard.tags.demo.showcase')}</div>
          </div>
          <div className={s.item}>
            <div className={s.label}>{t('landing.dashboard.tags.demo.slug')}</div>
            <div className={s.value}>showcase</div>
          </div>
        </div>

        <div className={s.right}>
          <div className={s.item}>
            <div className={s.label}>{t('landing.dashboard.tags.demo.layout')}</div>
            <div className={s.value}>{t('landing.dashboard.tags.demo.masonry')}</div>
            <OptionArrowSVG className={s.optArrowIcon} />
          </div>
          <div className={s.item}>
            <div className={s.label}>{t('landing.dashboard.tags.demo.description')}</div>
            <div className={s.value}>{t('landing.dashboard.tags.demo.showcaseDesc')}</div>
          </div>
        </div>
      </div>
    </div>
  )
}
