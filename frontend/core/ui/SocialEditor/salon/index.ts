import * as Logo from '@groupher/icons/logos'
import * as Icon from '@groupher/icons/site'

import { SOCIAL_LIST } from '~/const/social'
import useTheme from '~/hooks/useTheme'
import useTwBelt from '~/hooks/useTwBelt'
import type { TSpace } from '~/spec'

export { cn } from '~/css'

type TProps = {
  width: string
} & TSpace

export default function useSalon({ width, ...spacing }: TProps) {
  const { isLightTheme } = useTheme()
  const { cn, margin, fg, br, bg, shadow, fill, primary } = useTwBelt()

  return {
    wrapper: cn('mb-7', width, margin(spacing)),
    platforms: cn(
      'row-center wrap mt-4 mb-6 px-2 py-1.5 gap-x-3 gap-y-1.5 rounded-md w-full border',
      br('divider'),
    ),
    label: cn('text-sm mb-3', fg('title')),
    hint: cn('text-xs leading-relaxed', fg('digest')),
    inputWrapper: 'column gap-y-4',
    iconBox: 'align-both relative size-5 pointer rounded',
    iconActiveBar: cn(
      'absolute -bottom-2.5 size-1.5 circle',
      isLightTheme && 'opacity-65',
      primary('bg'),
    ),
    iconBoxActive: cn(bg('hoverBg'), shadow('md')),
    icon: cn('size-4 saturate-0 hover:saturate-100 hover:scale-110 trans-all-100', fill('digest')),
    iconActive: 'saturate-100',
  }
}

const SocialGlyph = {
  [SOCIAL_LIST.TIKTOK]: Logo.TikTok,
  [SOCIAL_LIST.EMAIL]: Icon.Envelope,
  [SOCIAL_LIST.TWITTER]: Logo.X,
  [SOCIAL_LIST.ZHIHU]: Logo.Zhihu,
  [SOCIAL_LIST.GITHUB]: Logo.GitHub,
  [SOCIAL_LIST.BILIBILI]: Logo.BiliBili,
  [SOCIAL_LIST.WECHAT]: Logo.WeChat,
  [SOCIAL_LIST.BOSS]: Logo.Boss,
  // [SOCIAL_LIST.LAGOU]: LagouSVG, 14,
  [SOCIAL_LIST.WEIBO]: Logo.Weibo,
}

export { SocialGlyph as Icon }
