import useTwBelt from '~/hooks/useTwBelt'

export default function useSalon() {
  const { cn, fg } = useTwBelt()

  return {
    wrapper: 'column gap-4 p-6',
    title: cn('bold-sm text-base', fg('title')),
    message: cn('text-sm leading-6', fg('digest')),
    field: 'column gap-1 text-sm',
    input: 'w-full rounded-md border px-2 py-1',
    footer: 'row justify-end gap-2',
    error: 'text-sm text-red-600',
  }
}
