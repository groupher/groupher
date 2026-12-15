import BiliBiliSVG from '@groupher/icons/logos/BiliBili'
import BossSVG from '@groupher/icons/logos/Boss'
import GithubSVG from '@groupher/icons/logos/GitHub'
import TikTokSVG from '@groupher/icons/logos/TikTok'
import TwitterSVG from '@groupher/icons/logos/Twitter'
import WeChatSVG from '@groupher/icons/logos/WeChat'
import WeiboSVG from '@groupher/icons/logos/Weibo'
import ZhihuSVG from '@groupher/icons/logos/Zhihu'
import EmailSVG from '@groupher/icons/site/Envelope'

import { SOCIAL_LIST } from '~/const/social'
import useTwBelt from '~/hooks/useTwBelt'
// import LagouSVG from '@groupher/icons/logos/Lagou'
import type { TSpace } from '~/spec'

export { cn } from '~/css'

type TProps = TSpace

export default function useSalon({ ...spacing }: TProps) {
  const { cn, margin, hover } = useTwBelt()

  return {
    wrapper: cn('row-center gap-3.5', margin(spacing)),
    socialBox: cn('align-both size-5', hover('bg')),
    icon: cn('size-4', hover('icon')),
  }
}

export const Icon = {
  [SOCIAL_LIST.TIKTOK]: TikTokSVG,
  [SOCIAL_LIST.EMAIL]: EmailSVG,
  [SOCIAL_LIST.TWITTER]: TwitterSVG,
  [SOCIAL_LIST.ZHIHU]: ZhihuSVG,
  [SOCIAL_LIST.GITHUB]: GithubSVG,
  [SOCIAL_LIST.BILIBILI]: BiliBiliSVG,
  [SOCIAL_LIST.WECHAT]: WeChatSVG,
  [SOCIAL_LIST.BOSS]: BossSVG,
  [SOCIAL_LIST.WEIBO]: WeiboSVG,
}
