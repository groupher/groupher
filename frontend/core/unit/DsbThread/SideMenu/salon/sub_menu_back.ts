import useTwBelt from '~/hooks/useTwBelt'

export default function useSalon(active = false) {
  const { cn, fill, hover, bg, primary } = useTwBelt()

  return {
    wrapper: cn(
      'group row-center no-underline px-1 py-0.5 w-fit rounded-lg',
      hover('box'),
      active && bg('hoverBg'),
    ),
    backIcon: cn('size-3.5 mr-1', fill('digest')),
    title: cn('text-sm', hover('fg'), active && primary('fg'), active && 'bold-sm'),
  }
}
