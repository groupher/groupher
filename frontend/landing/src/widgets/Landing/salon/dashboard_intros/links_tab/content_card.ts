import useTwBelt from '~/hooks/useTwBelt'

export default function useSalon() {
  const { cn, bg } = useTwBelt()

  return {
    wrapper: cn('column w-[440px] h-[540px] rounded-xl relative', bg('sandBox')),
  }
}
