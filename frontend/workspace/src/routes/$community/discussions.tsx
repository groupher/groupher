import { createFileRoute } from '@tanstack/react-router'

import PlannedWorkspace from '~/unit/DsbThread/PlannedWorkspace'

export const Route = createFileRoute('/$community/discussions')({
  component: () => <PlannedWorkspace title='dsb.workspace.discussions' />,
})
