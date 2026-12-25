import { Outlet, createFileRoute } from '@tanstack/react-router'
import Layout from '@workspace/components/layouts/alias'

export const Route = createFileRoute('/$community/alias')({
  component: AliasPage,
})

function AliasPage() {
  return (
    <Layout>
      <Outlet />
    </Layout>
  )
}
