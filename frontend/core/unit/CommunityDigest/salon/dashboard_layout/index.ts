import useTwBelt from '~/hooks/useTwBelt'

export default function useSalon(monitoring = false, compactImport = false) {
  const { cn, bg } = useTwBelt()
  return {
    wrapper: cn(
      'sticky top-0 z-20 w-full h-16',
      bg('pageBg'),
      monitoring && 'overflow-x-auto',
      compactImport && 'max-md:h-auto',
    ),
    inner: 'column justify-center mb-2 w-full',
    content: 'column-center justify-between',
    baseInfo: cn('row-between w-full pt-2.5', compactImport && 'max-md:flex-wrap max-md:gap-y-1'),
  }
}
