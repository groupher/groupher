import { ANCHOR } from '~/const/dom'
import { HEADER_LAYOUT } from '~/const/layout'
import useCommunityDigestViewport from '~/hooks/useCommunityDigestViewport'
import useHeaderLinks from '~/hooks/useHeaderLinks'
import AccountUnit from '~/ui/AccountUnit'
import ViewportTracker from '~/ui/ViewportTracker'
import CommunitySubscription from '~/unit/CommunitySubscription'

import useSalon, { cn } from '../salon/classic_layout'
import CommunityBrief from './CommunityBrief'
import ThreadTab from './ThreadTab'

export default function ClassicLayout() {
  const s = useSalon()

  const { layout } = useHeaderLinks()
  const { enterView, leaveView } = useCommunityDigestViewport()

  return (
    <>
      <div id={ANCHOR.GLOBAL_CLASSIC_ID} className={cn(s.wrapper, 'header-layout-community-brief')}>
        <CommunityBrief />
        <CommunitySubscription />
        {layout === HEADER_LAYOUT.RIGHT && <div className='grow' />}
        <ThreadTab right={layout === HEADER_LAYOUT.RIGHT ? 20 : 0} />
        <AccountUnit />
      </div>
      <ViewportTracker onEnter={enterView} onLeave={leaveView} rootMargin='-20px' />
    </>
  )
}
