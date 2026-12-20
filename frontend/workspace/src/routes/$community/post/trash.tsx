import { createFileRoute } from '@tanstack/react-router'
import Layout from '@workspace/components/layouts/post.trash'
import { loadTrash } from '@workspace/server/cms'

import { getAccountScope } from '~/stores/account/accountScope'
import PostTrash from '~/unit/DsbThread/CMS/Trash'

export const Route = createFileRoute('/$community/post/trash')({
  staleTime: 0,
  loader: ({ context, params }) =>
    loadTrash({
      data: {
        community: params.community,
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
      <PostTrash initialData={initialData} />
    </Layout>
  )
}
