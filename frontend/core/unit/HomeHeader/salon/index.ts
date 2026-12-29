import { COLOR } from '~/const/colors'
import useTwBelt from '~/hooks/useTwBelt'

export { cn } from '~/css'

type TProps = {
  isHome?: boolean
  extend?: boolean
  isSticky?: boolean
}

export default function useSalon({
  isHome = false,
  extend = false,
  isSticky = false,
}: TProps = {}) {
  const {
    cn,
    br,
    linkable,
    fg,
    bg,
    fill,
    hoverLink,
    hoverLinkIcon,
    VDivider,
    menu,
    rainbow,
    zIndex,
  } = useTwBelt()

  return {
    header: cn(
      'sticky top-0 backdrop-blur-sm trans-all-200',
      isSticky && 'border-b rounded-bl-2xl rounded-br-2xl',
      extend ? bg('pageBg') : bg('cardAlpha'),
      zIndex('header'),
      br('divider'),
    ),
    inner: cn(
      'row-between h-16',
      isHome
        ? 'px-4 max-lg:flex-wrap max-lg:h-auto max-lg:py-3 max-lg:gap-y-3 xl:px-0 xl:container-landing-content'
        : 'container-landing-content max-lg:px-3 max-lg:gap-x-3',
    ),
    brand: linkable(),
    links: cn(
      'row-center gap-x-4 mt-px min-w-0 whitespace-nowrap overflow-x-auto lg:ml-16',
      isHome && 'max-lg:order-last max-lg:w-full max-lg:justify-between max-lg:gap-x-0',
    ),
    linkItem: cn(hoverLink(), isHome && 'max-lg:px-1! max-lg:text-sm'),
    linkItemActive: fg('title'),
    stackLink: cn(hoverLink(), 'pl-3 hover:no-underline', isHome && 'max-lg:px-1! max-lg:text-sm'),
    linkActive: cn(fg('title'), bg('hoverBg')),
    //
    requestDemoLink: cn(hoverLink('text-sm'), 'pr-0!'),
    demoIcon: cn(hoverLinkIcon(), 'mt-px'),
    arrowIcon: cn(
      hoverLinkIcon(),
      '-rotate-90 mt-px mr-0 ml-1',
      isHome && 'max-lg:size-3 max-lg:ml-0.5',
    ),
    //
    extraInfo: cn('row-center justify-end', isHome ? 'lg:min-w-40' : 'min-w-40'),
    divider: cn(VDivider(), 'ml-3'),
    //
    panel: cn('w-32 mt-1', menu('bg')),
    menuBar: cn(menu('bar'), 'group pl-3'),
    menuIconBox: 'align-both w-8 h-8 min-w-8 mr-4 mt-0.5 rounded-md group-smoky-80',
    purpleBg: rainbow(COLOR.PURPLE, 'bgLite'),
    blueBg: rainbow(COLOR.BLUE, 'bgLite'),
    redBg: rainbow(COLOR.RED, 'bgLite'),
    cyanBg: rainbow(COLOR.CYAN, 'bgLite'),

    purpleIcon: rainbow(COLOR.PURPLE, 'fill'),
    blueIcon: rainbow(COLOR.BLUE, 'fill'),
    redIcon: rainbow(COLOR.RED, 'fill'),
    cyanIcon: rainbow(COLOR.CYAN, 'fill'),

    menuIcon: cn('size-5', fill('digest')),
    menuBarColumn: 'column !items-start py-2',
    menuTitle: menu('title'),
    menuDesc: cn('text-xs mt-1 pr-1 opacity-80', fg('digest')),
  }
}
