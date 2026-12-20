import { Outlet, createFileRoute } from '@tanstack/react-router'
import Layout from '@workspace/components/layouts/appearance'

export const Route = createFileRoute('/$community/appearance')({
  component: AppearancePage,
})

function AppearancePage() {
  return (
    <Layout>
      <Outlet />
    </Layout>
  )
}
