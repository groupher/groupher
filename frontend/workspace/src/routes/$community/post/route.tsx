import { Outlet, createFileRoute } from '@tanstack/react-router'
import Layout from '@workspace/components/layouts/post'

export const Route = createFileRoute('/$community/post')({
  component: PostPage,
})

function PostPage() {
  return (
    <Layout>
      <Outlet />
    </Layout>
  )
}
