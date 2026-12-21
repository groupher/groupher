import { createFileRoute } from '@tanstack/react-router'

import PlannedWorkspace from '~/unit/DsbThread/PlannedWorkspace'

export const Route = createFileRoute('/$community/my-work')({
  component: () => <PlannedWorkspace title='dsb.workspace.my_work' />,
})
