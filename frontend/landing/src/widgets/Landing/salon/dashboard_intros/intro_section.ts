import useTwBelt from '~/hooks/useTwBelt'

import type { TIntroSection } from '../../DashboardIntros/spec'
import { gradient } from './backdrop'

export default function useSalon(id: TIntroSection) {
  const { cn, fg } = useTwBelt()
  return {
    wrapper: 'dashboard-intro-section relative isolate px-5 py-10 scroll-mt-16',
    mobileBackground: cn(
      'dashboard-intro-mobile-bg absolute inset-0 pointer-events-none -z-10',
      gradient[id],
    ),
    heading: cn('dashboard-intro-heading text-2xl font-semibold', fg('title')),
    summary: cn('dashboard-intro-summary text-sm mt-2', fg('digest')),
    frame: 'dashboard-intro-frame relative mx-auto w-full overflow-clip',
    canvas: 'dashboard-intro-canvas absolute origin-top-left',
    checklist: 'mx-auto mt-3 grid max-w-xl gap-x-5 gap-y-2 sm:grid-cols-2',
  }
}
