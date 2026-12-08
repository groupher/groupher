import { communityQueries } from '@community/query/queries'
import { communityPublicPath } from '@community/server/public-path'
import { Outlet, createFileRoute } from '@tanstack/react-router'

import { toEffectivePagiConfig } from '~/lib/pagination/params'
import { dsbKeys } from '~/query'
import type { TDsb } from '~/spec'
import KanbanThread from '~/unit/KanbanThread'

export const Route = createFileRoute('/$community/kanban/_layout')({
  loader: async ({ context, params, parentMatchPromise }) => {
    await parentMatchPromise
    const mobile = context.requestContext.mobilePagination
    const config = toEffectivePagiConfig(
      context.queryClient.getQueryData<TDsb>(dsbKeys.slug(params.community)),
      mobile,
    )
    return context.queryClient.fetchQuery(communityQueries.kanban(params.community, config))
  },
  head: ({ params, matches }) => ({
    links: [{ rel: 'canonical', href: communityPublicPath(params.community, '/kanban', matches) }],
  }),
  component: KanbanBoardLayout,
})

function KanbanBoardLayout() {
  return (
    <>
      <KanbanThread />
      <Outlet />
    </>
  )
}
