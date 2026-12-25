import { createFileRoute } from '@tanstack/react-router'

import Activity from '~/unit/DsbThread/Activity'

export const Route = createFileRoute('/$community/activity')({
  component: Activity,
})
