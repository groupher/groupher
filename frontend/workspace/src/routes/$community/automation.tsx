import { createFileRoute } from '@tanstack/react-router'

import PlannedWorkspace from '~/unit/DsbThread/PlannedWorkspace'

export const Route = createFileRoute('/$community/automation')({
  component: () => <PlannedWorkspace title='dsb.workspace.automation' />,
})
