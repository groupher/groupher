import { Outlet, createFileRoute } from '@tanstack/react-router'
import Layout from '@workspace/components/layouts/kanban'

export const Route = createFileRoute('/$community/kanban')({
  component: KanbanPage,
})

function KanbanPage() {
  return (
    <Layout>
      <Outlet />
    </Layout>
  )
}
