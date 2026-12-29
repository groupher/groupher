import { createFileRoute } from '@tanstack/react-router'
import Layout from '@workspace/components/layouts/doc.layout'

import DocLayoutFaq from '~/unit/DsbThread/Appearance/DocLayout/Faq'

export const Route = createFileRoute('/$community/doc/layout/faq')({
  component: DocLayoutFaqPage,
})

function DocLayoutFaqPage() {
  return (
    <Layout>
      <DocLayoutFaq />
    </Layout>
  )
}
