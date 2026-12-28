import useAccount from '~/stores/account/hooks'
import useCommunity from '~/stores/community/hooks'

import PostChoice from './PostChoice'

export default function PostSubscription({
  innerId,
  thread = 'POST',
}: {
  innerId: number
  thread?: 'POST' | 'DOC' | 'TICKET'
}) {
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
  if (thread === 'TICKET') {
    return (
      <section key={JSON.stringify([accountScope, slug, innerId])} aria-label='工单订阅'>
        <PostChoice {...props} option='TICKET_ACTIVITY' />
      </section>
    )
  }
  if (thread === 'DOC') {
    return (
      <section key={JSON.stringify([accountScope, slug, innerId])} aria-label='文档订阅'>
        <PostChoice {...props} option='DOC_RELEASE' />
      </section>
    )
  }
  return (
    <section key={JSON.stringify([accountScope, slug, innerId])} aria-label='帖子订阅'>
      <PostChoice {...props} option='POST_COMMENT' />
      <PostChoice {...props} option='POST_SOLUTION' />
      <PostChoice {...props} option='POST_REFERENCE' />
    </section>
  )
}
