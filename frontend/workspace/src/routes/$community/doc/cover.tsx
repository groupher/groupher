import { createFileRoute } from '@tanstack/react-router'
import Layout from '@workspace/components/layouts/doc.cover'

import DocsCover from '~/unit/DsbThread/CMS/Docs/Cover'

export const Route = createFileRoute('/$community/doc/cover')({
  component: DocCoverPage,
})

function DocCoverPage() {
  const { docs } = Route.useRouteContext()
  return (
    <Layout>
      <DocsCover collectionId={docs.collectionId} collectionSlug={docs.slug} />
    </Layout>
  )
}
