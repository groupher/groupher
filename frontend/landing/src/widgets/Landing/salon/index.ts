import { COLOR } from '~/const'
import useTheme from '~/hooks/useTheme'
import useTwBelt from '~/hooks/useTwBelt'
import useWallpaper from '~/hooks/useWallpaper'

// import { getGlowOpacity, getGlowBackground, getPathGradient } from './metric'
import { getCursorGradient, getPathGradient } from './metric'

export { cn } from '~/css'

export default function useSalon() {
  const { isLightTheme } = useTheme()
  const { cn, fg, bg, fill, container, rainbow, primary, menu, landingTitle, sexyBorder } =
    useTwBelt()
  const { source } = useWallpaper()

  const colorText = 'grayscale-50 bold-sm'
  const colorFill = ''

  return {
    wrapper: cn('column-align-both relative h-full w-full', container()),
    inner: 'column-align-both relative s-full',
    banner: 'column-center relative w-full pt-16',
    githubInfo: cn('row-center mt-12 mb-3 hover:underline pointer', fg('digest')),
    githubIcon: 'size-4 mr-1.5',
    githubText: 'clip-text bold text-base',
    githubIconStyle: { fill: getCursorGradient(source) },
    textGradientStyle: { background: `linear-gradient(to top, ${getPathGradient(source)})` },
    title: cn(landingTitle(), 'text-5xl opacity-70 mb-6 mt-4'),
    iconHead: 'opacity-80 row-center gap-x-4 relative mt-5 mb-4',
    iconFootBar: cn(
      'absolute bottom-2 w-60 h-4 -left-5 rounded-md',
      bg('digest'),
      isLightTheme ? 'opacity-10' : 'opacity-20',
    ),
    icon: 'size-9 inline-block mr-1 -mt-1 z-20',
    desc: cn('inline-flex items-center text-center text-lg', fg('digest')),
    //
    focus: cn('bold-sm mx-0.5', fg('title')),
    //
    purpleFill: cn(rainbow(COLOR.PURPLE, 'fill'), colorFill),
    blueFill: cn(rainbow(COLOR.BLUE, 'fill'), colorFill),
    redFill: cn(rainbow(COLOR.RED, 'fill'), colorFill),
    cyanFill: cn(rainbow(COLOR.CYAN, 'fill'), colorFill),

    purpleText: cn(rainbow(COLOR.PURPLE, 'fg'), colorText),
    blueText: cn(rainbow(COLOR.BLUE, 'fg'), colorText),
    redText: cn(rainbow(COLOR.RED, 'fg'), colorText),
    cyanText: cn(rainbow(COLOR.CYAN, 'fg'), colorText),
    //
    buttonGroup: 'row-center mt-6 -ml-5 gap-x-4 w-auto',
    startButton: cn(
      'inline-flex h-8 items-center justify-center rounded-lg px-8 text-sm font-medium hover:opacity-90 focus-visible:outline-2 focus-visible:outline-offset-2',
      primary('bg'),
      fg('button.fg'),
    ),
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
