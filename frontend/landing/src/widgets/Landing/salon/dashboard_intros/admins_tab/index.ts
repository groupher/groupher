import { COLOR } from '~/const/colors'
import useTwBelt from '~/hooks/useTwBelt'

export default function useSalon() {
  const { cn, fg, rainbow } = useTwBelt()

  return {
    wrapper: 'relative dashboard-access-widget',
    notes: cn('text-sm absolute bottom-4 left-12 opacity-80', fg('digest')),
    highlight: cn('bold-sm ml-1 mr-1', rainbow(COLOR.PINK, 'fg')),
  }
}
