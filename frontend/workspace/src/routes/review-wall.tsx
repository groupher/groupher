import { createFileRoute } from '@tanstack/react-router'
import PlatformReviewBoundary from '@workspace/components/PlatformReviewBoundary'

import AlertWall from '~/unit/AlertWall'

export const Route = createFileRoute('/review-wall')({ component: PlatformAlertWallPage })

function PlatformAlertWallPage() {
  return (
    <PlatformReviewBoundary>
      <AlertWall />
    </PlatformReviewBoundary>
  )
}
