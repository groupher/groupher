import useTwBelt from '~/hooks/useTwBelt'

export default function useSalon() {
  const { cn, fg } = useTwBelt()
  return {
    wrapper: 'column min-w-0 gap-3',
    row: 'row min-w-0 max-w-full flex-wrap items-center gap-3 break-words',
    changes: 'column min-w-0 gap-2 break-words text-sm',
    item: 'flex flex-wrap items-center gap-2 break-all',
    conflict: cn('text-sm', fg('rainbow.red')),
    input: cn('min-w-0 max-w-full rounded-md border px-2 py-1', fg('title')),
  }
}
