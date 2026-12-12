import useTwBelt from '~/hooks/useTwBelt'

export default function useSalon() {
  const { cn, dimDark } = useTwBelt()
  return {
    background: cn('absolute inset-x-0 bottom-0 top-1/5 rounded-t-2xl trans-all-200', dimDark()),
  }
}
