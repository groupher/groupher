import { createFileRoute } from '@tanstack/react-router'
import PlatformReviewBoundary from '@workspace/components/PlatformReviewBoundary'

import PendingQueue from '~/unit/CMSReview/PendingQueue'

export const Route = createFileRoute('/review-queue')({ component: PlatformReviewQueuePage })

function PlatformReviewQueuePage() {
  return (
    <PlatformReviewBoundary>
      <PendingQueue />
    </PlatformReviewBoundary>
  )
}
