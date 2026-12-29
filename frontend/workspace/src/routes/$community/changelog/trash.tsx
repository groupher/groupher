import { createFileRoute } from '@tanstack/react-router'
import Layout from '@workspace/components/layouts/changelog.trash'
import { loadTrash } from '@workspace/server/cms'

import { THREAD } from '~/const/thread'
import { getAccountScope } from '~/stores/account/accountScope'
import CommunityPostTrash from '~/unit/DsbThread/CMS/Trash'

export const Route = createFileRoute('/$community/changelog/trash')({
  staleTime: 0,
  loader: ({ context, params }) =>
    loadTrash({
      data: {
        community: params.community,
        thread: THREAD.CHANGELOG,
        accountScope: getAccountScope(
          context.workspaceAccount.user?.login
            ? { login: context.workspaceAccount.user.login }
            : null,
        ),
      },
    }),
  component: TrashPage,
})

function TrashPage() {
  const initialData = Route.useLoaderData()

  return (
    <Layout>
      <CommunityPostTrash initialData={initialData} thread={THREAD.CHANGELOG} />
    </Layout>
  )
}
