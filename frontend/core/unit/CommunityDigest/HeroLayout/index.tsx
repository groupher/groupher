import useCommunityDigestViewport from '~/hooks/useCommunityDigestViewport'
import useHeaderLinks from '~/hooks/useHeaderLinks'
import usePublicThreads from '~/hooks/usePublicThreads'
import useViewingThread from '~/hooks/useViewingThread'
import useCommunity from '~/stores/community/hooks'
import TabBar from '~/ui/TabBar'
import ViewportTracker from '~/ui/ViewportTracker'
import CommunitySubscription from '~/unit/CommunitySubscription'
import CustomHeaderLinks from '~/unit/HeaderLinks'

import useSalon from '../salon/hero_layout'
import CommunityBrief from './CommunityBrief'

export default function HeroLayout() {
  const s = useSalon()

  const navigate = useNavigate()
  const { enterView, leaveView } = useCommunityDigestViewport()
  const publicThreads = usePublicThreads()
  const activeThread = useViewingThread()
  const community = useCommunity()
  const { getCustomLinks } = useHeaderLinks()

  const customLinks = getCustomLinks()

  return (
    <div className={s.wrapper}>
      <div className={s.inner}>
        <CommunityBrief />
        <div className={s.tabs}>
          <CommunitySubscription />
          <TabBar
            source={publicThreads}
            onChange={(path) => void navigate({ to: `/${community.slug}/${path}` as never })}
            active={activeThread}
            withIcon
          />
          <CustomHeaderLinks links={customLinks} />
        </div>
        <ViewportTracker onEnter={enterView} onLeave={leaveView} />
      </div>
    </div>
  )
}
import { useNavigate } from '@tanstack/react-router'
