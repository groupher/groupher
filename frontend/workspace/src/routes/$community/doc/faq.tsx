import { createFileRoute } from '@tanstack/react-router'
import Layout from '@workspace/components/layouts/doc.faq'

import FaqEditor from '~/unit/DsbThread/CMS/Docs/FaqEditor'

export const Route = createFileRoute('/$community/doc/faq')({
  component: DocFaqPage,
})

function DocFaqPage() {
  return (
    <Layout>
      <FaqEditor />
    </Layout>
  )
}
