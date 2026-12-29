import useTwBelt from '~/hooks/useTwBelt'

export default function useSalon() {
  const { cn, fg, br } = useTwBelt()

  return {
    wrapper: 'column w-full min-w-0 max-w-3xl px-8',
    holder: cn(
      'row-center justify-center border border-dashed rounded-xl py-24 mt-4 text-sm',
      br('divider'),
      fg('digest'),
    ),
  }
}
