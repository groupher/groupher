import useTwBelt from '~/hooks/useTwBelt'

export default function useSalon(compact = false) {
  const { cn, fg, br } = useTwBelt()
  return {
    button: cn(
      'row-center h-8 gap-2 text-sm px-1 mb-2 rounded-md border',
      compact ? 'w-8 justify-center mx-auto' : 'w-full',
      fg('digest'),
      br('divider'),
    ),
    icon: 'size-3.5 shrink-0',
    panel: 'column w-56 gap-2',
    input: cn('h-8 w-full border rounded-md px-2 text-sm', br('divider'), fg('digest')),
    results: 'column max-h-72 overflow-y-auto',
  }
}
