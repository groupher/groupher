import useTwBelt from '~/hooks/useTwBelt'

export default function useSalon() {
  const { cn, br, fg, bg } = useTwBelt()
  return {
    toolbar: cn('flex flex-wrap items-center gap-3 py-3 text-sm', fg('title')),
    control: cn('rounded-md border px-2 py-1 text-sm', br('divider'), fg('title')),
    scroll: cn('overflow-x-auto rounded-lg border', br('divider')),
    header: cn('flex h-10 items-stretch text-xs', bg('hoverBg'), fg('digest')),
    label: cn(
      'sticky left-0 z-10 w-52 shrink-0 truncate border-r px-3 text-left content-center',
      br('divider'),
      bg('card'),
      fg('title'),
    ),
    row: cn('flex items-stretch border-t text-sm', br('divider')),
    lane: 'relative shrink-0',
    week: cn('inline-flex h-full items-center border-l px-2', br('divider')),
    bar: (selected: boolean) =>
      cn(
        'absolute top-2.5 h-7 rounded-md border px-2 text-left text-xs overflow-hidden truncate',
        br('divider'),
        bg('hoverBg'),
        fg('title'),
        selected && 'ring-2 ring-current',
      ),
    grid: cn('absolute inset-y-0 border-l pointer-events-none', br('divider')),
    today: 'absolute inset-y-0 border-l-2 border-blue-500 pointer-events-none',
    wires: cn('absolute top-0 pointer-events-none', fg('digest')),
    stripe: (finish: boolean) => cn('absolute inset-y-0 w-2', finish ? 'right-0' : 'left-0'),
    note: cn('p-3 text-sm', fg('digest')),
    backlog: 'mt-5 space-y-2 text-sm',
  }
}
