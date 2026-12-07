import { dashQueries } from '@dash/query/queries'
import { useSuspenseQuery } from '@tanstack/react-query'
import { createFileRoute, notFound } from '@tanstack/react-router'

import type { TTicket } from '~/spec'
import TicketWorkbench from '~/unit/DsbThread/Kanban/TicketWorkbench'

export const Route = createFileRoute('/$community/kanban/ticket/$id')({
  loader: async ({ context, params }) => {
    const ticket = await context.queryClient.fetchQuery(
      dashQueries.ticketInternal(params.community, params.id),
    )
    if (!ticket) throw notFound()
  },
  component: TicketDetailPage,
})

function TicketDetailPage() {
  const params = Route.useParams()
  const current = useSuspenseQuery(dashQueries.ticketInternal(params.community, params.id))
  if (current.isError) throw current.error
  const activeTicket = current.data as TTicket | null
  if (!activeTicket) throw notFound()
  return <TicketWorkbench key={activeTicket.id} ticket={activeTicket} />
}
