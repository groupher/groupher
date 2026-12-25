import { createFileRoute } from '@tanstack/react-router'
import Layout from '@workspace/components/layouts/post.content'
import { workspaceQueries } from '@workspace/query/queries'

import { toEffectivePagiConfig } from '~/lib/pagination/params'
import { dsbKeys } from '~/query'
import type { TDsb } from '~/spec'
import Posts from '~/unit/DsbThread/CMS/Posts'

export const Route = createFileRoute('/$community/post/content')({
  staleTime: 60_000,
  loader: ({ context, params }) =>
    context.queryClient.ensureQueryData(
      workspaceQueries.posts(
        params.community,
        toEffectivePagiConfig(
          context.queryClient.getQueryData<TDsb>(dsbKeys.slug(params.community)),
        ),
      ),
    ),
  component: PostContentPage,
})

function PostContentPage() {
  return (
    <Layout>
      <Posts />
    </Layout>
  )
}
