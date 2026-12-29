import { Outlet, createFileRoute } from '@tanstack/react-router'
import Layout from '@workspace/components/layouts/doc'

export const Route = createFileRoute('/$community/doc')({
  component: DocPage,
})

function DocPage() {
  return (
    <Layout>
      <Outlet />
    </Layout>
  )
}
