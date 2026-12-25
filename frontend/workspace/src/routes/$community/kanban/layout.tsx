import { createFileRoute } from '@tanstack/react-router'
import Layout from '@workspace/components/layouts/kanban.layout'

import KanbanLayout from '~/unit/DsbThread/Appearance/KanbanLayout'

export const Route = createFileRoute('/$community/kanban/layout')({
  component: KanbanLayoutPage,
})

function KanbanLayoutPage() {
  return (
    <Layout>
      <KanbanLayout />
    </Layout>
  )
}
