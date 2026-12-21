import useTwBelt from '~/hooks/useTwBelt'

export default function useSalon(compact = false) {
  const { cn, fg, bg, br, primary } = useTwBelt()
  return {
    wrapper: cn('w-full shrink-0 gap-1 mb-3', compact ? 'column items-center' : 'row-center'),
    tab: (active: boolean) =>
      cn(
        'group relative row-center justify-center h-8 gap-1 px-1 rounded-md no-underline text-xs whitespace-nowrap',
        compact && 'w-8',
        active ? cn(bg('hoverBg'), primary('fg'), !compact && 'grow') : fg('digest'),
      ),
    icon: 'size-3.5 shrink-0',
    tooltip: cn(
      'absolute top-full mt-1 hidden group-hover:block group-focus-visible:block pointer-events-none z-30 whitespace-nowrap text-xs rounded border px-2 py-1 shadow-sm',
      bg('pageBg'),
      br('divider'),
      fg('digest'),
    ),
  }
}
