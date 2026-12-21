import useTwBelt from '~/hooks/useTwBelt'

import { DSB_DOC } from '../../constant'

type TProps = {
  collapsed: boolean
}

export default function useSalon({ collapsed }: TProps) {
  const { cn, fg, scrollbar, br } = useTwBelt()

  return {
    wrapper: cn(
      'column h-full min-h-screen transition-all duration-150 ease-out',
      collapsed ? 'w-0 min-w-0' : 'w-40 min-w-40',
      fg('digest'),
    ),
    menuStack: 'grid grid-cols-1 w-full overflow-visible grid-rows-[auto_minmax(0,1fr)_auto]',
    header: cn('min-w-0', collapsed && 'w-14 -translate-x-20'),
    menuLayer: cn(
      'column w-full min-w-0 col-start-1 row-start-2 min-h-0',
      collapsed ? 'overflow-visible' : 'overflow-hidden',
    ),
    menuContent: cn(
      'column min-h-0 flex-1',
      collapsed ? 'overflow-visible' : 'overflow-y-auto overflow-x-hidden',
      !collapsed && scrollbar('thin'),
    ),
    footer: cn(
      'min-w-0 shrink-0 pt-2 mt-2 border-t',
      br('divider'),
      collapsed && 'w-14 -translate-x-20 align-both',
    ),
    collapsedRail: cn('-translate-x-20', DSB_DOC.COLLAPSED_MENU_OFFSET),
  }
}
