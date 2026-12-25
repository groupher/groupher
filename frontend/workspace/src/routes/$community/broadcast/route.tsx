import { Outlet, createFileRoute } from '@tanstack/react-router'
import Layout from '@workspace/components/layouts/broadcast'

export const Route = createFileRoute('/$community/broadcast')({
  component: BroadcastPage,
})

function BroadcastPage() {
  return (
    <Layout>
      <Outlet />
    </Layout>
  )
}
