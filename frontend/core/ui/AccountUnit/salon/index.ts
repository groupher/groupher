import { includes } from 'ramda'

import { COMMUNITY_LAYOUT } from '~/const/layout'
import useLayout from '~/hooks/useLayout'
import useTheme from '~/hooks/useTheme'
import useTwBelt from '~/hooks/useTwBelt'
import type { TSpace } from '~/spec'

type TProps = TSpace & { workspace?: boolean; withName?: boolean }

export default function useSalon({ workspace = false, withName = false, ...spacing }: TProps) {
  const { cn, margin, fg, bg, br, fill, hover } = useTwBelt()
  const { communityLayout } = useLayout()
  const { isLightTheme } = useTheme()

  const normalWrapper = cn(
    'row-center',
    workspace && 'w-full min-w-0',
    workspace && !withName && 'justify-center',
    margin(spacing),
  )
  const withBgWrapper = cn(
    'row-center border h-8 w-44 rounded-lg px-2 py-1.5 pointer shadow-md',
    br('divider'),
    bg('alphaBg'),
    margin(spacing),
  )

  const isHeroLayout = communityLayout === COMMUNITY_LAYOUT.HERO
  const wrapper =
    !workspace && includes(communityLayout, [COMMUNITY_LAYOUT.SIDEBAR])
      ? withBgWrapper
      : normalWrapper

  return {
    wrapper,
    hoverBox: cn(
      'group align-both size-6 rounded border border-transparent pointer',
      workspace && 'shrink-0',
      isHeroLayout && bg('hoverBg'),
      `hover:${bg('hoverBg')}`,
      `hover:${br('divider')}`,
    ),
    nickname: cn('text-sm ml-2.5', workspace && 'min-w-0 truncate', fg('digest')),
    unLoginIcon: cn('size-3 pointer', fill('digest'), hover('icon')),

    loadingBox: cn('size-4 rounded animate-pulse', isLightTheme ? bg('divider') : bg('digest')),
  }
}
