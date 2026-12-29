import { createFileRoute } from '@tanstack/react-router'
import Layout from '@workspace/components/layouts/tags'

import Tags from '~/unit/DsbThread/Tags'

export const Route = createFileRoute('/$community/tags')({
  component: TagsPage,
})

function TagsPage() {
  return (
    <Layout>
      <Tags />
    </Layout>
  )
}
