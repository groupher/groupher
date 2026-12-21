import { createFileRoute } from '@tanstack/react-router'

import PlannedWorkspace from '~/unit/DsbThread/PlannedWorkspace'

export const Route = createFileRoute('/$community/ai-agent')({
  component: () => <PlannedWorkspace title='dsb.workspace.ai_agent' />,
})
