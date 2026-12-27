import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { fireEvent, render, screen, waitFor } from '@testing-library/react'
import { expect, it, vi } from 'vitest'

import { browserGraphQLRequest } from '~/graphql/client'

import Inbox from './Inbox'

vi.mock('~/hooks/useTrans', () => ({ default: () => ({ t: (key: string) => key }) }))
vi.mock('~/ui/Modal', () => ({
  default: ({ children }: { children: React.ReactNode }) => children,
}))
vi.mock('~/graphql/client', () => ({ browserGraphQLRequest: vi.fn() }))
vi.mock('~/graphql/authoring', () => ({ graphql: (source: string) => source }))

it('continues an empty pending page, replays the original read and isolates the next account', async () => {
  const request = vi.mocked(browserGraphQLRequest)
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } })
  const entry = {
    id: 'a',
    read: false,
    readRef: 'ref',
    actorCount: 1,
    activityAt: '2026-12-01',
    activityType: 'reply',
  }
  request.mockImplementation(async (query, variables, options) => {
    const name = String(query)
    if (name.includes('ViewerMailbox')) return { me: { mailbox: { unreadTotalCount: 1 } } }
    if (name.includes('MarkRead(')) return { markRead: { state: 'COMPLETE', affectedCount: 1 } }
    if (name.includes('MarkReadAll')) {
      const count = request.mock.calls.filter(([doc]) => String(doc).includes('MarkReadAll')).length
      return { markReadAll: { state: ['PENDING', 'PARTIAL', 'COMPLETE'][count - 1] } }
    }
    const after = (variables as { pagi: { cursor: { after: string | null } } }).pagi.cursor.after
    const next = options?.accountScope === 'a' && !after
    return {
      pagedNotifications: {
        entries: after ? [entry] : [],
        pending: next,
        continuation: next ? 'opaque' : null,
      },
    }
  })
  const view = (scope: string) => (
    <QueryClientProvider client={client}>
      <Inbox key={scope} scope={scope} onClose={() => {}} />
    </QueryClientProvider>
  )
  const ui = render(view('a'))
  fireEvent.click(await screen.findByText('inbox.more'))
  fireEvent.click(await screen.findByText('inbox.mark'))
  await waitFor(() =>
    expect(
      request.mock.calls.some(
        ([, variables]) => JSON.stringify(variables) === JSON.stringify({ reference: 'ref' }),
      ),
    ).toBe(true),
  )
  const button = screen.getByText('inbox.all')
  fireEvent.click(button)
  await waitFor(() => expect(button).not.toBeDisabled())
  fireEvent.click(button)
  await waitFor(() => expect(button).not.toBeDisabled())
  fireEvent.click(button)
  await waitFor(() => expect(button).not.toBeDisabled())
  const reads = request.mock.calls.filter(([doc]) => String(doc).includes('MarkReadAll'))
  expect(reads).toHaveLength(3)
  expect(reads[2][1]).toEqual(reads[0][1])
  expect(reads[0][1]).toEqual(reads[1][1])
  ui.rerender(view('b'))
  await screen.findByText('inbox.empty')
  expect(screen.queryByText('inbox.mark')).toBeNull()
  client.clear()
})
