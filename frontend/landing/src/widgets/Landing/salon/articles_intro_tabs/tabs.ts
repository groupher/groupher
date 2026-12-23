import LandingChangelog from '@groupher/icons/landing/LandingChangelog'
import LandingDocs from '@groupher/icons/landing/LandingDocs'
import LandingForum from '@groupher/icons/landing/LandingForum'
import LandingRoadmap from '@groupher/icons/landing/LandingRoadmap'

import { COLOR } from '~/const/colors'
import { THREAD } from '~/const/thread'
import useTwBelt from '~/hooks/useTwBelt'

export { cn } from '~/css'

export default function useSalon() {
  const { cn, fg, rainbow } = useTwBelt()

  return {
    wrapper: 'grid grid-cols-2 sm:grid-cols-4 w-full max-w-280 gap-y-6 items-start relative',
    tabItem: cn('column-center relative group w-full pb-10', 'smoky-80'),
    indicator: 'absolute bottom-0 h-1 w-12 rounded-full border-b-4',
    tabActive: 'opacity-100',

    arrowIcon:
      'size-12 absolute -top-0.5 -left-6 opacity-40 scale-y-75 animate-pulse motion-reduce:animate-none',
    spinIcon:
      'size-7 absolute top-2 -left-4 animate-spin animate-infinite animate-duration-[10000ms] motion-reduce:animate-none',

    fillBlue: rainbow(COLOR.BLUE, 'fill'),
    fillOrange: rainbow(COLOR.ORANGE, 'fill'),
    fillCyan: rainbow(COLOR.CYAN, 'fill'),

    purpleBorder: rainbow(COLOR.PURPLE, 'border'),
    blueBorder: rainbow(COLOR.BLUE, 'border'),
    redBorder: rainbow(COLOR.RED, 'border'),
    cyanBorder: rainbow(COLOR.CYAN, 'border'),

    title: cn(
      'text-lg font-medium mb-1.5 mt-4 trans-all-100',
      `group-hover:${fg('title')}`,
      fg('digest'),
    ),
    titleActive: cn('bold', fg('title')),

    desc: cn('text-sm px-2 group-smoky-80', fg('digest')),
    descActive: '!opacity-100',

    //
    icon: 'h-11 w-14 sm:h-13 sm:w-17',
  }
}

export const ICON = {
  [THREAD.POST]: LandingForum,
  [THREAD.KANBAN]: LandingRoadmap,
  [THREAD.CHANGELOG]: LandingChangelog,
  [THREAD.DOC]: LandingDocs,
}
