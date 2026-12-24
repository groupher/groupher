import useTwBelt from '~/hooks/useTwBelt'
import useWallpaper from '~/hooks/useWallpaper'

import { getPathGradient } from './metric'

export { cn } from '~/css'

export default function useSalon() {
  const { source } = useWallpaper()
  const { cn, fg, fill, container, menu, sexyBorder } = useTwBelt()

  return {
    textGradientStyle: { background: `linear-gradient(to top, ${getPathGradient(source)})` },
    wrapper: cn('column-align-both relative h-full w-full', container()),
    inner: 'column-align-both relative s-full',
    firstScreen:
      'landing-first-screen column-center w-full px-4 xl:px-0 xl:container-landing-content',
    hero: 'landing-hero-layout',
    banner: 'landing-hero-copy column relative w-full',
    title: cn('landing-hero-title mb-5', fg('digest')),
    emphasis: fg('title'),
    desc: cn('landing-hero-desc', fg('digest')),
    //
    buttonGroup: 'flex items-center mt-7 gap-x-4 w-auto',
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
