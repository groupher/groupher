import Layout from '@dash/components/layouts/kanban.content'
import { dashQueries } from '@dash/query/queries'
import { createFileRoute } from '@tanstack/react-router'

import { toEffectivePagiConfig } from '~/lib/pagination/params'
import { dsbKeys } from '~/query'
import type { TDsb } from '~/spec'
import Kanban from '~/unit/KanbanThread'

export const Route = createFileRoute('/$community/kanban/content')({
  staleTime: 0,
  loader: async ({ context, params }) => {
    await context.queryClient.fetchQuery(
      dashQueries.kanban(
        params.community,
        toEffectivePagiConfig(
          context.queryClient.getQueryData<TDsb>(dsbKeys.slug(params.community)),
        ),
      ),
    )
  },
  component: KanbanContentPage,
})

function KanbanContentPage() {
  return (
    <Layout>
      <Kanban internal />
    </Layout>
  )
}
