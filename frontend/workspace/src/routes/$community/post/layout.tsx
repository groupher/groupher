import { createFileRoute } from '@tanstack/react-router'
import Layout from '@workspace/components/layouts/post.layout'

import PostLayout from '~/unit/DsbThread/Appearance/PostLayout'

export const Route = createFileRoute('/$community/post/layout')({
  component: PostLayoutPage,
})

function PostLayoutPage() {
  return (
    <Layout>
      <PostLayout />
    </Layout>
  )
}
