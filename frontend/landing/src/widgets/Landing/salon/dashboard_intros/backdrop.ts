import { DSB_ROUTE } from '~/const/route'
import { cn } from '~/css'

import type { TIntroSection } from '../../DashboardIntros/spec'

export const gradient = {
  [DSB_ROUTE.APPEARANCE]: 'landing-gradient-purple',
  [DSB_ROUTE.POST]: 'landing-gradient-blue',
  [DSB_ROUTE.SEO]: 'landing-gradient-cyan',
  [DSB_ROUTE.TAGS]: 'landing-gradient-green',
  [DSB_ROUTE.ADMINS]: 'landing-gradient-red',
  [DSB_ROUTE.CLASSIC]: 'landing-gradient-brown',
  [DSB_ROUTE.INOUT]: 'landing-gradient-yellow',
} satisfies Record<TIntroSection, string>

export default function useSalon() {
  return {
    wrapper: 'dashboard-intro-backdrop pointer-events-none -z-10',
    layer: (id: TIntroSection, active: boolean) =>
      cn(
        'absolute inset-0 transition-opacity duration-500 motion-reduce:transition-none',
        gradient[id],
        active ? 'opacity-100' : 'opacity-0',
      ),
  }
}
