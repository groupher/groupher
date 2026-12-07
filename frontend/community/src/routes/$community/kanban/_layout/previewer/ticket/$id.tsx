import { communityQueries } from '@community/query/queries'
import { communityPublicPath } from '@community/server/public-path'
import { requireCanonicalPreviewMask } from '@community/utils/preview-route'
import { useQuery } from '@tanstack/react-query'
import { createFileRoute, notFound } from '@tanstack/react-router'

import Drawer from '~/ui/@Drawer'
import Panel from '~/unit/KanbanThread/Feedback/Panel'

export const Route = createFileRoute('/$community/kanban/_layout/previewer/ticket/$id')({
  beforeLoad: ({ location, params, matches }) => {
    requireCanonicalPreviewMask(
      location,
      communityPublicPath(params.community, `/ticket/${params.id}`, matches),
    )
  },
  loader: async ({ context, params }) => {
    const ticket = await context.queryClient.fetchQuery({
      ...communityQueries.ticket(params.community, Number(params.id)),
      staleTime: 0,
    })
    if (!ticket) throw notFound()
  },
  component: TicketPreview,
})

function TicketPreview() {
  const { community, id } = Route.useParams()
  const result = useQuery({
    ...communityQueries.ticket(community, Number(id)),
  })
  if (result.isError) throw result.error
  const ticket = result.data
  if (!ticket) throw notFound()
  return (
    <Drawer resetKey={id}>
      <Panel
        key={id}
        community={community}
        ticketNumber={Number(id)}
        title={ticket.title || `#${id}`}
        onClose={() => window.history.back()}
      />
    </Drawer>
  )
}
