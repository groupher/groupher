import * as Icon from '@groupher/icons/site'

import { COLOR } from '~/const/colors'
import MENU from '~/const/menu'
import useTwBelt from '~/hooks/useTwBelt'

export { cn } from '~/css'

export default function useSalon() {
  const { cn, menu, fill, rainbow } = useTwBelt()

  return {
    wrapper: cn(menu('bar'), 'row-between gap-2 px-1 py-1'),
    title: cn(menu('title'), 'text-xs whitespace-nowrap'),
    deleteTitle: cn(
      menu('title'),
      'text-xs whitespace-nowrap',
      `group-hover/menubar:${rainbow(COLOR.RED, 'fg')}`,
    ),

    ARROW_RIGHT: 'size-2.5 ml-0.5 rotate-180',
    ARROW_LEFT: 'size-2.5 ml-0.5',
    ARROW_TO_BOTTOM: 'rotate-180',
    DELETE: `group-hover/menubar:${rainbow(COLOR.RED, 'fill')}`,
    icon: cn('size-3.5', fill('digest')),
  }
}

export const MenuIcon = {
  [MENU.ARROW_LEFT]: Icon.ArrowLeft,
  [MENU.ARROW_TO_LEFT]: Icon.ArrowUp,
  [MENU.ARROW_RIGHT]: Icon.ArrowLeft,
  [MENU.ARROW_TO_RIGHT]: Icon.ArrowUp, // TODO

  [MENU.ARROW_UP]: Icon.ArrowLeft,
  [MENU.ARROW_DOWN]: Icon.ArrowLeft,

  [MENU.ARROW_TO_TOP]: Icon.ArrowUp,
  [MENU.ARROW_TO_BOTTOM]: Icon.ArrowUp,
  [MENU.SETTING]: Icon.Settings,
  [MENU.DELETE]: Icon.Delete,
}
