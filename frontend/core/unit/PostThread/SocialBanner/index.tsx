import * as Logo from '@groupher/icons/logos'
// import BiliBiliSVG from '@groupher/icons/logos/BiliBili'
// import AppStoreSVG from '@groupher/icons/logos/AppStoreBadge'
import type { FC } from 'react'

import type { TSpace } from '~/spec'
// import AppStoreSVG from '@groupher/icons/logos/AppStore'
// import LagouSVG from '@groupher/icons/logos/Lagou'

import useSalon, { cn } from './salon'

type TProps = TSpace

const SocialBanner: FC<TProps> = ({ ...spacing }) => {
  const s = useSalon({ ...spacing })

  return (
    <div className={s.wrapper}>
      <div className={s.iconBox}>
        <Logo.GitHubCompact className={s.icon} />
      </div>

      <div className={s.iconBox}>
        <Logo.X className={s.icon} />
      </div>

      <div className={s.iconBox}>
        <Logo.WeChat className={s.icon} />
      </div>

      <div className={s.iconBox}>
        <Logo.Discord className={cn(s.icon, 'size-5')} />
      </div>

      <div className={s.iconBox}>
        <Logo.TikTok className={s.icon} />
      </div>
      {/* <div className={s.iconBox}>
        <AppStoreSVG className={s.icon} />
      </div> */}
      {/* <div className={s.iconBox}>
        <BiliBiliSVG className={s.icon} />
      </div> */}
    </div>
  )
}

export default SocialBanner
