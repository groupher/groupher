import { Outlet, createFileRoute } from '@tanstack/react-router'
import Layout from '@workspace/components/layouts/third-part'

export const Route = createFileRoute('/$community/third-part')({
  component: ThirdPartPage,
})

function ThirdPartPage() {
  return (
    <Layout>
      <Outlet />
    </Layout>
  )
}
