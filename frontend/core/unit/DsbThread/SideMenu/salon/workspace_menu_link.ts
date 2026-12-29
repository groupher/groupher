import useTwBelt from '~/hooks/useTwBelt'

export default function useSalon(active = false) {
  const { cn, fill, fg, bg, primary, hover } = useTwBelt()

  return {
    wrapper: cn(
      'group row-center h-8 w-full shrink-0 justify-start rounded-lg no-underline text-left pointer trans-all-100',
      `hover:${bg('hoverBg')}`,
      active && bg('hoverBg'),
    ),
    iconBox: 'align-both size-5 shrink-0',
    icon: cn('size-3.5', fill('digest')),
    title: cn(
      'ml-2 text-sm',
      fg('digest'),
      hover('fg'),
      active && primary('fg'),
      active && 'bold-sm',
    ),
  }
}
