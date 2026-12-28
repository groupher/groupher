import useTwBelt from '~/hooks/useTwBelt'

export default function useSalon() {
  const { cn, fg, bg, br } = useTwBelt()

  return {
    panel: 'column max-h-[75dvh] gap-4 overflow-y-auto px-6 py-8',
    title: cn('text-xl bold-sm', fg('title')),
    actions: 'row flex-wrap gap-2',
    button: cn(
      'min-h-10 rounded-lg border px-3 text-sm disabled:opacity-50 focus-visible:outline-2',
      br('divider'),
      fg('title'),
      bg('card'),
    ),
    active: 'bold-sm underline underline-offset-4',
    list: 'column max-h-80 gap-3 overflow-y-auto overscroll-contain',
    row: cn('row justify-between gap-3 border-b py-3', br('divider')),
    label: cn('column gap-1 text-sm', fg('title')),
    detailButton: 'text-left underline underline-offset-4 focus-visible:outline-2',
    detail: 'column gap-2 break-words',
    time: cn('text-xs', fg('digest')),
    status: cn('text-sm', fg('digest')),
    error: 'text-sm text-rainbow-red',
  }
}
