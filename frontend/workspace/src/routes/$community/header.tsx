import { createFileRoute } from '@tanstack/react-router'
import Layout from '@workspace/components/layouts/header'

import Header from '~/unit/DsbThread/Header'

export const Route = createFileRoute('/$community/header')({
  component: HeaderPage,
})

function HeaderPage() {
  return (
    <Layout>
      <Header />
    </Layout>
  )
}
