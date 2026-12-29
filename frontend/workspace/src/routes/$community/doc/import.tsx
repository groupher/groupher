import { createFileRoute } from '@tanstack/react-router'
import Layout from '@workspace/components/layouts/doc.import'

import DocsImport from '~/unit/DsbThread/CMS/Docs/Import'

export const Route = createFileRoute('/$community/doc/import')({
  component: DocImportPage,
})

function DocImportPage() {
  return (
    <Layout>
      <DocsImport />
    </Layout>
  )
}
