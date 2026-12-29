import { useParams } from '@tanstack/react-router'

import useAccount from '~/stores/account/hooks'

import AccountPost from './AccountPost'
import NotFound from './NotFound'

/** A public 404 can still have an authenticated Post representation for the current reader. */
export default function AccountPostFallback() {
  const { community, id } = useParams({ strict: false })
  const { accountScope, loading } = useAccount()
  if (loading) return <div role='status' aria-busy='true' />
  if (!community || !id || !accountScope) return <NotFound />
  return (
    <AccountPost key={accountScope} community={community} id={id} accountScope={accountScope} />
  )
}
