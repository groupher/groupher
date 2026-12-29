import { Fragment, type ReactNode, useEffect } from 'react'

import useAccount from '~/stores/account/hooks'

import AuthRequired from './AuthRequired'
import RoutePending from './RoutePending'

/** Keeps every Workspace surface behind the single AccountStore authentication result. */
export default function WorkspaceAccountBoundary({
  children,
  admittedAccountScope,
  revalidate,
}: {
  children: ReactNode
  admittedAccountScope?: string
  revalidate?: () => void
}) {
  const { isLogin, loading, accountScope } = useAccount()
  const changedAccount = !!admittedAccountScope && isLogin && accountScope !== admittedAccountScope

  useEffect(() => {
    if (!loading && changedAccount) revalidate?.()
  }, [loading, changedAccount, accountScope, revalidate])

  if (loading || changedAccount) return <RoutePending />
  if (!isLogin) return <AuthRequired action='open Workspace' />

  return <Fragment key={accountScope}>{children}</Fragment>
}
