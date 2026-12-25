import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { render, screen } from '@testing-library/react'
import { parse } from 'graphql'

import { GraphQLRequestError } from '~/graphql/client'
import { ticketQueries } from '~/query/ticket'

import TicketCaseList from './TicketCaseList'

vi.mock('~/stores/account/hooks', () => ({ default: () => ({ accountScope: 'user:owner' }) }))
vi.mock('~/schemas/pages/ticket', async (load) => ({
  ...(await load<typeof import('~/schemas/pages/ticket')>()),
  ticketPageInternal: parse(
    'query PagedTicketsInternal { tickets: ticketPageInternal { entries { id } } ticketPageInternal: me { login } }',
  ),
}))
vi.mock('~/query/ticket', async (load) => ({
  ...(await load<typeof import('~/query/ticket')>()),
  ticketQueries: { internalPage: vi.fn() },
}))
vi.mock('~/hooks/useTrans', () => ({ default: () => ({ t: (key: string) => key }) }))
vi.mock('~/stores/community/hooks', () => ({ default: () => ({ slug: 'home' }) }))
vi.mock('~/platform', () => ({
  Link: ({ children }: { children: React.ReactNode }) => <a>{children}</a>,
}))

describe('internal Case list', () => {
  const denial = (path: string[]) =>
    new GraphQLRequestError(Response.json({}), [{ extensions: { code: 4353 }, path }])
  it.each([
    {
      label: 'aliased root denied',
      error: denial(['tickets']),
      entries: [],
      text: 'ticket.internal.denied',
    },
    {
      label: 'sibling denied',
      error: denial(['ticketPageInternal']),
      entries: [],
      text: 'ticket.management.failed',
    },
    {
      label: 'nested field denied',
      error: denial(['tickets', 'entries']),
      entries: [],
      text: 'ticket.management.failed',
    },
    { label: 'empty', error: null, entries: [], text: 'ticket.case_list.empty' },
    {
      label: 'success',
      error: null,
      entries: [{ id: '1', title: 'First Case', status: 'TODO', members: [] }],
      text: 'First Case',
    },
    {
      label: 'failed',
      error: new TypeError('offline'),
      entries: [],
      text: 'ticket.management.failed',
    },
  ])('renders $label', async ({ error, entries, text }) => {
    const client = new QueryClient({ defaultOptions: { queries: { retry: false } } })
    vi.mocked(ticketQueries.internalPage).mockReturnValue({
      queryKey: ['caseList'],
      queryFn: async () => {
        if (error) throw error
        return { entries }
      },
    } as unknown as ReturnType<typeof ticketQueries.internalPage>)
    render(
      <QueryClientProvider client={client}>
        <TicketCaseList filter={{}} />
      </QueryClientProvider>,
    )
    expect(await screen.findByText(text)).toBeInTheDocument()
    if (error) expect(screen.queryByText('ticket.case_list.empty')).not.toBeInTheDocument()
  })
})
