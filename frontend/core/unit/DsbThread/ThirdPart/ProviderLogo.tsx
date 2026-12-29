import * as Logo from '@groupher/icons/logos'
import type { ComponentType, SVGProps } from 'react'

import type { TThirdPartyAnalyticsProvider } from '~/lib/thirdPartyAnalytics'

const logos = {
  ga: Logo.GoogleAnalytics,
  gtm: Logo.GoogleTagManager,
  clarity: Logo.MicrosoftClarity,
  plausible: Logo.PlausibleAnalytics,
  fathom: Logo.FathomAnalytics,
} satisfies Record<TThirdPartyAnalyticsProvider, ComponentType<SVGProps<SVGSVGElement>>>

type Props = {
  provider: TThirdPartyAnalyticsProvider
  className: string
}

export default function ProviderLogo({ provider, className }: Props) {
  const Brand = logos[provider]
  return <Brand aria-hidden className={className} />
}
