import { createFileRoute } from '@tanstack/react-router'
import Layout from '@workspace/components/layouts/threads'

import Threads from '~/unit/DsbThread/Threads'

export const Route = createFileRoute('/$community/threads')({
  component: ThreadsPage,
})

function ThreadsPage() {
  return (
    <Layout>
      <Threads />
    </Layout>
  )
}
