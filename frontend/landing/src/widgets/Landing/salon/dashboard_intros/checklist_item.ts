import { COLOR } from '~/const/colors'
import useTwBelt from '~/hooks/useTwBelt'
import type { TColor } from '~/spec'

type TProps = TColor

export default function useSalon({ color = COLOR.BLACK }: TProps) {
  const { cn, fg, rainbow } = useTwBelt()

  return {
    wrapper: 'row-center gap-x-2.5',
    icon: cn('size-4 shrink-0 opacity-70', rainbow(color, 'fill')),
    text: cn('text-sm leading-relaxed', fg('digest')),
  }
}
