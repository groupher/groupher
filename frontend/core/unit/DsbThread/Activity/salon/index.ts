import useTwBelt from '~/hooks/useTwBelt'

export default function useSalon() {
  const { cn, br, fg } = useTwBelt()
  return {
    wrapper: 'column w-10/12 min-w-0',
    status: cn('py-16 text-center text-sm', fg('digest')),
    retry: cn('mt-2 underline text-sm', fg('title')),
    list: 'column',
    row: cn('row-between items-start gap-4 border-b py-4', br('divider')),
    details: 'column gap-1 min-w-0',
    title: cn('text-sm bold-sm', fg('title')),
    description: cn('text-sm break-words', fg('digest')),
    meta: cn('column items-end gap-1 shrink-0 text-xs', fg('digest')),
  }
}
