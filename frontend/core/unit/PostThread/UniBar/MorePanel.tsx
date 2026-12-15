import LinkSVG from '@groupher/icons/site/ArrowUpRight'
import ReportSVG from '@groupher/icons/site/Flag'
import SettingSVG from '@groupher/icons/site/Settings'

import { DASH_SITE_URL } from '~/config'
import useTrans from '~/hooks/useTrans'
import { Link } from '~/platform'
import useCommunity from '~/stores/community/hooks'
import HomeLogo from '~/ui/HomeLogo'

import MenuBar from './MenuBar'
import useSalon from './salon/more_panel'

export default function MorePanel() {
  const s = useSalon()
  const { slug } = useCommunity()
  const { t } = useTrans()

  return (
    <div className={s.wrapper}>
      <Link href={`${DASH_SITE_URL}/${slug}`} navigation='document' className={s.linkable}>
        <MenuBar>
          <div className={s.iconBox}>
            <SettingSVG className={s.dashboardIcon} />
          </div>
          {t('dashboard')}
          <div className='grow' />
          <LinkSVG className={s.linkIcon} />
        </MenuBar>
      </Link>

      <div className={s.divider} />
      <MenuBar>
        <div className={s.iconBox}>
          <ReportSVG className={s.icon} />
        </div>
        {t('report')}
      </MenuBar>
      <MenuBar>
        <div className={s.iconBox}>
          <HomeLogo size={4} />
        </div>
        {t('groupher.feedback')}
      </MenuBar>
    </div>
  )
}
