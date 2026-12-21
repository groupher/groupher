import { createFileRoute } from '@tanstack/react-router'

import PlannedWorkspace from '~/unit/DsbThread/PlannedWorkspace'

export const Route = createFileRoute('/$community/feedback-insights')({
  component: () => <PlannedWorkspace title='dsb.workspace.feedback_insights' />,
})
