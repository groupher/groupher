import { createFileRoute } from '@tanstack/react-router'
import Layout from '@workspace/components/layouts/assets'
import { loadAssets } from '@workspace/server/cms'

import { getAccountScope } from '~/stores/account/accountScope'
import AssetsHub from '~/unit/DsbThread/AssetsHub'

export const Route = createFileRoute('/$community/assets')({
  staleTime: 0,
  loader: ({ context, params }) =>
    loadAssets({
      data: {
        community: params.community,
        accountScope: getAccountScope(
          context.workspaceAccount.user?.login
            ? { login: context.workspaceAccount.user.login }
            : null,
        ),
      },
    }),
  component: AssetsPage,
})

function AssetsPage() {
  const initialData = Route.useLoaderData()

  return (
    <Layout>
      <AssetsHub initialData={initialData} />
    </Layout>
  )
}
