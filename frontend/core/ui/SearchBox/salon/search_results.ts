import useTwBelt from '~/hooks/useTwBelt'

export default function useSalon() {
  const { cn, fg, br } = useTwBelt()
  return {
    wrapper: cn('p-6', fg('title')),
    form: 'row-center gap-3',
    input: cn('flex-1 min-w-0 border rounded-md px-3 py-2', br('divider')),
    list: 'max-h-96 overflow-y-auto mt-4',
    result: cn('block py-3 border-b', br('divider')),
    digest: cn('line-clamp-2 my-1 text-sm', fg('digest')),
    stats: cn('text-xs', fg('digest')),
  }
}
