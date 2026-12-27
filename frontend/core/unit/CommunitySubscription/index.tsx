import useAccount from '~/stores/account/hooks'
import useCommunity from '~/stores/community/hooks'

import Panel from './Panel'

/** Drops any open selection and retry identity when the account or community changes. */
export default function CommunitySubscription() {
  const { accountScope } = useAccount()
  const { slug, title, subscriptionChoicesEnabled } = useCommunity()
  if (!subscriptionChoicesEnabled || !accountScope || !slug) return null

  return (
    <Panel
      key={JSON.stringify([accountScope, slug])}
      scope={accountScope}
      slug={slug}
      title={title || slug}
    />
  )
}
