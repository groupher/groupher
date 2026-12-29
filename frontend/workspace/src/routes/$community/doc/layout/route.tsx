import { Outlet, createFileRoute } from '@tanstack/react-router'
import Layout from '@workspace/components/layouts/doc.layout'

export const Route = createFileRoute('/$community/doc/layout')({
  component: DocLayoutPage,
})

function DocLayoutPage() {
  return (
    <Layout>
      <Outlet />
    </Layout>
  )
}
