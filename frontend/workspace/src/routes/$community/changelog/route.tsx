import { Outlet, createFileRoute } from '@tanstack/react-router'
import Layout from '@workspace/components/layouts/changelog'

export const Route = createFileRoute('/$community/changelog')({
  component: ChangelogPage,
})

function ChangelogPage() {
  return (
    <Layout>
      <Outlet />
    </Layout>
  )
}
