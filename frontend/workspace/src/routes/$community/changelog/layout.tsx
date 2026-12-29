import { createFileRoute } from '@tanstack/react-router'
import Layout from '@workspace/components/layouts/changelog.layout'

import ChangelogLayout from '~/unit/DsbThread/Appearance/ChangelogLayout'

export const Route = createFileRoute('/$community/changelog/layout')({
  component: ChangelogLayoutPage,
})

function ChangelogLayoutPage() {
  return (
    <Layout>
      <ChangelogLayout />
    </Layout>
  )
}
