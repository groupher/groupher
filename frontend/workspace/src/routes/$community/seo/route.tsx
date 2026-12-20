import { Outlet, createFileRoute } from '@tanstack/react-router'
import Layout from '@workspace/components/layouts/seo'

export const Route = createFileRoute('/$community/seo')({
  component: SeoPage,
})

function SeoPage() {
  return (
    <Layout>
      <Outlet />
    </Layout>
  )
}
