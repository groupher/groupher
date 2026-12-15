import DiscordSVG from '@groupher/icons/logos/Discord'
import GithubSVG from '@groupher/icons/logos/GitHubCompact'
import TikTokSVG from '@groupher/icons/logos/TikTok'
// import BiliBiliSVG from '@groupher/icons/logos/BiliBili'
import WeChatSVG from '@groupher/icons/logos/WeChat'
// import AppStoreSVG from '@groupher/icons/logos/AppStoreBadge'
import TwitterSVG from '@groupher/icons/logos/X'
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
        <GithubSVG className={s.icon} />
      </div>

      <div className={s.iconBox}>
        <TwitterSVG className={s.icon} />
      </div>

      <div className={s.iconBox}>
        <WeChatSVG className={s.icon} />
      </div>

      <div className={s.iconBox}>
        <DiscordSVG className={cn(s.icon, 'size-5')} />
      </div>

      <div className={s.iconBox}>
        <TikTokSVG className={s.icon} />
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
