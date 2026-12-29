import { createFileRoute } from '@tanstack/react-router'
import Layout from '@workspace/components/layouts/communities'

import Communities from '~/unit/DsbThread/CMS/Communities'

export const Route = createFileRoute('/$community/communities')({
  component: CommunitiesPage,
})

function CommunitiesPage() {
  return (
    <Layout>
      <Communities />
    </Layout>
  )
}
