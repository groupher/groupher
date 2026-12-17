import useTwBelt from '~/hooks/useTwBelt'
import type { TColorName } from '~/spec'

export default function useSalon() {
  const { cn, fg, rainbow } = useTwBelt()
  return {
    wrapper: 'dashboard-intro-nav py-4',
    link: (current: boolean, color: TColorName) =>
      cn(
        'flex items-center gap-3 rounded-md py-1.5 text-base focus-visible:outline-auto',
        current ? rainbow(color, 'fg') : fg('digest'),
        current && 'font-semibold',
      ),
    icon: 'size-4 shrink-0 fill-current',
  }
}
