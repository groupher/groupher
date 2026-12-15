import type { ReactNode } from 'react'

import AccountStoreProvider from '~/stores/account/provider'

import DashAccountBoundary from './DashAccountBoundary'
import PlatformInsightsLink from './PlatformInsightsLink'

/** Supplies the formal account session to platform routes outside a Community shell. */
export default function PlatformReviewBoundary({
  children,
  showNavigation = true,
}: {
  children: ReactNode
  showNavigation?: boolean
}) {
  return (
    <AccountStoreProvider>
      <DashAccountBoundary>
        {showNavigation && (
          <PlatformInsightsLink className='text-digest mx-auto block max-w-5xl px-5 pt-5 text-sm underline' />
        )}
        {children}
      </DashAccountBoundary>
    </AccountStoreProvider>
  )
}
