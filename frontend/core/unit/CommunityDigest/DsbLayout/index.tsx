import { ANCHOR } from '~/const/dom'
import { DOCS, FEEDBACK } from '~/const/route'
import useCommunityDigestViewport from '~/hooks/useCommunityDigestViewport'
import ArrowLinker from '~/ui/ArrowLinker'
import ViewportTracker from '~/ui/ViewportTracker'

import useSalon from '../salon/dashboard_layout'
import CommunityBrief from './CommunityBrief'
import { workspaceCommunityHref } from './public-links'

export default function DsbLayout({
  monitoring = false,
  compactImport = false,
}: {
  monitoring?: boolean
  compactImport?: boolean
}) {
  const s = useSalon(monitoring, compactImport)

  const { enterView, leaveView } = useCommunityDigestViewport()

  return (
    <div className={s.wrapper} id={ANCHOR.GLOBAL_CLASSIC_ID}>
      <div className={s.inner}>
        <div className={s.content}>
          <div className={s.baseInfo}>
            <CommunityBrief compactImport={compactImport} />
            <div className='grow' />
            <ArrowLinker href={workspaceCommunityHref(FEEDBACK)} noColor>
              反馈
            </ArrowLinker>
            <ArrowLinker href={workspaceCommunityHref(DOCS)} className='mr-4' noColor>
              文档
            </ArrowLinker>
          </div>
        </div>
      </div>
      <ViewportTracker onEnter={enterView} onLeave={leaveView} />
    </div>
  )
}
