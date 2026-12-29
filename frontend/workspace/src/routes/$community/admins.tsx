import { createFileRoute } from '@tanstack/react-router'
import Layout from '@workspace/components/layouts/admins'

import Admin from '~/unit/DsbThread/Admin'

export const Route = createFileRoute('/$community/admins')({
  component: AdminsPage,
})

function AdminsPage() {
  return (
    <Layout>
      <Admin />
    </Layout>
  )
}
