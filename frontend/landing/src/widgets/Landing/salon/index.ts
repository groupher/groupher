import { COLOR } from '~/const'
import useTwBelt from '~/hooks/useTwBelt'
import useWallpaper from '~/hooks/useWallpaper'

// import { getGlowOpacity, getGlowBackground, getPathGradient } from './metric'
import { getCursorGradient, getPathGradient } from './metric'

export { cn } from '~/css'

export default function useSalon() {
  const { cn, fg, fill, container, rainbow, menu, landingTitle, sexyBorder } = useTwBelt()
  const { source } = useWallpaper()

  const colorText = 'grayscale-50 bold-sm'

  return {
    wrapper: cn('column-align-both relative h-full w-full', container()),
    inner: 'column-align-both relative s-full',
    firstScreen: 'landing-first-screen column-center w-full',
    banner: 'column-center relative w-full pt-8 sm:pt-11',
    githubInfo: cn('row-center mt-12 mb-3 hover:underline pointer', fg('digest')),
    githubIcon: 'size-4 mr-1.5',
    githubText: 'clip-text bold text-base',
    githubIconStyle: { fill: getCursorGradient(source) },
    textGradientStyle: { background: `linear-gradient(to top, ${getPathGradient(source)})` },
    title: cn(landingTitle(), 'text-5xl lg:scale-105 opacity-80 mb-6 mt-4'),
    iconHead: 'landing-stickers row-center gap-x-5 sm:gap-x-6 mt-5 mb-4',
    icon: 'h-11 w-14 sm:h-13 sm:w-17',
    desc: cn('inline-flex items-center text-center text-lg', fg('digest')),
    //
    focus: cn('bold-sm mx-0.5', fg('title')),
    //
    purpleText: cn(rainbow(COLOR.PURPLE, 'fg'), colorText),
    blueText: cn(rainbow(COLOR.BLUE, 'fg'), colorText),
    redText: cn(rainbow(COLOR.RED, 'fg'), colorText),
    cyanText: cn(rainbow(COLOR.CYAN, 'fg'), colorText),
    //
    buttonGroup: 'row-center mt-6 sm:mt-9 -ml-5 gap-x-4 w-auto',
    //
    demoPanel: cn('column gap-x-0.5 py-0.5 w-32', menu('bg')),
    demoItem: cn(menu('bar'), 'py-1'),
    demoItemTitle: menu('title'),
    outLink: menu('link'),
    arrow: cn('size-3.5 rotate-180 ml-0.5', fill('digest')),
    //
    divider: cn('mb-20 mt-14', sexyBorder()),
    faqWrapper: 'w-full mt-32 pl-52 pr-48',
    //
    tryArrow: cn(
      'absolute -right-5 top-0.5 size-4 rotate-180 opacity-65 hidden group-hover:block trans-all-100',
      fill('button.fg'),
    ),
  }
}
