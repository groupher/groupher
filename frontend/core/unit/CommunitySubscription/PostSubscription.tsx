import useAccount from '~/stores/account/hooks'
import useCommunity from '~/stores/community/hooks'

import PostChoice from './PostChoice'

export default function PostSubscription({ innerId }: { innerId: number }) {
  const { accountScope } = useAccount()
  const { slug, subscriptionChoicesEnabled } = useCommunity()
  if (
    !subscriptionChoicesEnabled ||
    !accountScope ||
    !slug ||
    !Number.isSafeInteger(innerId) ||
    innerId < 1
  )
    return null

  const props = { accountScope, community: slug, innerId }
  return (
    <section key={JSON.stringify([accountScope, slug, innerId])} aria-label='帖子订阅'>
      <PostChoice {...props} option='POST_COMMENT' />
      <PostChoice {...props} option='POST_SOLUTION' />
    </section>
  )
}
