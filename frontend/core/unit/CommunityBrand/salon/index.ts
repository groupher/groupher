import { BRAND_LAYOUT } from '~/const/layout'
import useLayout from '~/hooks/useLayout'
import useTwBelt from '~/hooks/useTwBelt'
import type { TSpace } from '~/spec'

type TProps = {
  className?: string
} & TSpace

export default function useSalon({ className, ...spacing }: TProps) {
  const { cn, fg, margin } = useTwBelt()

  const { brandLayout } = useLayout()
  const noMargin = brandLayout === BRAND_LAYOUT.TEXT

  return {
    wrapper: cn('row-center', className, margin(spacing)),
    brandLogo: 'size-5 mr-1',
    logo: 'size-5 mr-1 rounded-md object-cover overflow-hidden',
    title: cn('text-base bold-sm grow max-w-[80px] line-clamp-1', noMargin && 'ml-2', fg('digest')),
    //
  }
}
