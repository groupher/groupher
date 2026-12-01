import useTwBelt from '~/hooks/useTwBelt'

export { cn } from '~/css'

export default function useSalon() {
  const { cn, bg, br, fg } = useTwBelt()

  return {
    wrapper: cn(
      'row-between w-full rounded-lg border px-3 py-2 mb-4',
      bg('hoverBg'),
      br('divider'),
    ),
    message: cn('text-sm', fg('digest')),
    parked: cn('text-sm', fg('digest')),
  }
}
