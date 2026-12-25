import { useSuspenseQuery } from '@tanstack/react-query'
import { createFileRoute, notFound } from '@tanstack/react-router'
import { workspaceQueries } from '@workspace/query/queries'

import type { TTicket } from '~/spec'
import { getAccountScope } from '~/stores/account/accountScope'
import useAccount from '~/stores/account/hooks'
import TicketWorkbench from '~/unit/DsbThread/Kanban/TicketWorkbench'

export const Route = createFileRoute('/$community/kanban/ticket/$id')({
  loader: async ({ context, params }) => {
    const ticket = await context.queryClient.fetchQuery(
      workspaceQueries.ticketInternal(
        params.community,
        params.id,
        getAccountScope(
          context.workspaceAccount.user?.login
            ? { login: context.workspaceAccount.user.login }
            : null,
        ),
      ),
    )
    if (!ticket) throw notFound()
  },
  component: TicketDetailPage,
})

function TicketDetailPage() {
  const params = Route.useParams()
  const { accountScope } = useAccount()
  const current = useSuspenseQuery(
    workspaceQueries.ticketInternal(params.community, params.id, accountScope),
  )
  if (current.isError) throw current.error
  const activeTicket = current.data as TTicket | null
  if (!activeTicket) throw notFound()
  return <TicketWorkbench key={`${accountScope}:${activeTicket.id}`} ticket={activeTicket} />
}
