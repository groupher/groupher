import { createFileRoute } from '@tanstack/react-router'
import Layout from '@workspace/components/layouts/kanban.content'
import { workspaceQueries } from '@workspace/query/queries'

import { toEffectivePagiConfig } from '~/lib/pagination/params'
import { dsbKeys } from '~/query'
import type { TDsb } from '~/spec'
import { getAccountScope } from '~/stores/account/accountScope'
import Kanban from '~/unit/KanbanThread'

export const Route = createFileRoute('/$community/kanban/content')({
  staleTime: 0,
  loader: async ({ context, params }) => {
    await context.queryClient.fetchQuery(
      workspaceQueries.kanban(
        params.community,
        toEffectivePagiConfig(
          context.queryClient.getQueryData<TDsb>(dsbKeys.slug(params.community)),
        ),
        getAccountScope(
          context.workspaceAccount.user?.login
            ? { login: context.workspaceAccount.user.login }
            : null,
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
