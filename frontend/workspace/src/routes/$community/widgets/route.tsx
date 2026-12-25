import { Outlet, createFileRoute } from '@tanstack/react-router'
import Layout from '@workspace/components/layouts/widgets'

export const Route = createFileRoute('/$community/widgets')({
  component: WidgetsPage,
})

function WidgetsPage() {
  return (
    <Layout>
      <Outlet />
    </Layout>
  )
}
