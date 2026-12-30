import useTwBelt from '~/hooks/useTwBelt'

export default function useSalon() {
  const { cn, fg, panel } = useTwBelt()
  return {
    wrapper: panel('column gap-4'),
    title: cn('text-lg font-semibold', fg('title')),
    row: 'flex flex-wrap items-center gap-3',
    label: 'inline-flex items-center gap-2 text-sm',
    section: 'column gap-2',
    description: cn('text-sm leading-6', fg('digest')),
    error: cn('text-sm leading-6', fg('rainbow.red')),
  }
}
