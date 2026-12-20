import { createFileRoute } from '@tanstack/react-router'
import Layout from '@workspace/components/layouts/footer'

import Footer from '~/unit/DsbThread/Footer'

export const Route = createFileRoute('/$community/footer')({
  component: FooterPage,
})

function FooterPage() {
  return (
    <Layout>
      <Footer />
    </Layout>
  )
}
