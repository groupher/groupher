import useTwBelt from '~/hooks/useTwBelt'

export default function useSalon() {
  const { cn, bg, fg, br } = useTwBelt()
  return {
    views: cn('inline-flex rounded-lg border p-1 gap-1 mb-4', br('divider')),
    view: (active: boolean) =>
      cn(
        'px-3 py-1 rounded-md text-sm',
        active ? bg('hoverBg') : '',
        active ? fg('title') : fg('digest'),
      ),
    wrapper: 's-full',
  }
}
