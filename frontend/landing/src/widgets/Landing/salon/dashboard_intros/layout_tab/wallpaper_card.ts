import useTwBelt from '~/hooks/useTwBelt'

export default function useSalon() {
  const { cn, bg, shadow, dimDark } = useTwBelt()

  return {
    wrapper: cn('absolute inset-x-0 bottom-0 top-1/5 rounded-2xl p-1', bg('card'), shadow('sm')),
    background: cn('s-full rounded-xl trans-all-200', dimDark()),
  }
}
