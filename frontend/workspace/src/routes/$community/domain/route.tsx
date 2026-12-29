import { Outlet, createFileRoute } from '@tanstack/react-router'
import Layout from '@workspace/components/layouts/domain'

export const Route = createFileRoute('/$community/domain')({
  component: DomainPage,
})

function DomainPage() {
  return (
    <Layout>
      <Outlet />
    </Layout>
  )
}
