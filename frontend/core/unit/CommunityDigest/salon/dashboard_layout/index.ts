import useTwBelt from '~/hooks/useTwBelt'

export default function useSalon(monitoring = false) {
  const { cn, bg } = useTwBelt()
  return {
    wrapper: cn('sticky top-0 z-20 w-full h-16', bg('pageBg'), monitoring && 'overflow-x-auto'),
    inner: 'column justify-center mb-2 w-full',
    content: 'column-center justify-between',
    baseInfo: 'row-between w-full pt-2.5',
  }
}
