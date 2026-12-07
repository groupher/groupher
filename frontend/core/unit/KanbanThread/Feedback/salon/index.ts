import useTwBelt from '~/hooks/useTwBelt'

export default function useSalon() {
  const { cn, fg, br } = useTwBelt()
  return {
    panel: cn('column gap-5 p-5 sm:p-8', fg('title')),
    header: 'row-between gap-3',
    subtitle: 'min-w-0 break-words text-sm font-medium',
    title: 'min-w-0 break-words text-lg font-semibold',
    nav: 'flex flex-wrap items-center gap-3 text-sm',
    button: cn(
      'max-w-full break-words rounded px-1 py-0.5 text-start underline underline-offset-4',
      fg('digest'),
    ),
    link: 'max-w-full break-words',
    row: cn('flex flex-col items-start gap-2 border-b py-3', br('divider')),
    stats: cn('flex flex-wrap items-center gap-x-3 gap-y-1 text-sm', fg('digest')),
    board: 'row-between flex-wrap gap-3 py-2',
    count: 'inline-flex items-center gap-2 text-sm',
    filter: cn('rounded border px-2 py-1', br('divider')),
  }
}
