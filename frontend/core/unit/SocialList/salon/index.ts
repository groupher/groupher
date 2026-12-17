import * as Logo from '@groupher/icons/logos'
import * as Icon from '@groupher/icons/site'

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

const SocialGlyph = {
  [SOCIAL_LIST.TIKTOK]: Logo.TikTok,
  [SOCIAL_LIST.EMAIL]: Icon.Envelope,
  [SOCIAL_LIST.TWITTER]: Logo.Twitter,
  [SOCIAL_LIST.ZHIHU]: Logo.Zhihu,
  [SOCIAL_LIST.GITHUB]: Logo.GitHub,
  [SOCIAL_LIST.BILIBILI]: Logo.BiliBili,
  [SOCIAL_LIST.WECHAT]: Logo.WeChat,
  [SOCIAL_LIST.BOSS]: Logo.Boss,
  [SOCIAL_LIST.WEIBO]: Logo.Weibo,
}

export { SocialGlyph as Icon }
