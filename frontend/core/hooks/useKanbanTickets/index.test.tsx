import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { renderHook, waitFor } from '@testing-library/react'
import { createElement, type ReactNode } from 'react'

import type { TicketCardFieldsFragment } from '~/graphql/generated/graphql'

import useKanbanTickets from './index'

const mocks = vi.hoisted(() => ({
  kanban: vi.fn(),
  statsBatch: vi.fn(),
}))

vi.mock('~/hooks/usePagiConfig', () => ({
  default: () => ({
    config: { defaultSize: 20, mode: 'PAGE', revision: 1 },
    ready: true,
  }),
}))
vi.mock('~/query', () => ({
  Q: {
    article: { statsBatch: mocks.statsBatch },
    ticket: { kanban: mocks.kanban, page: vi.fn() },
  },
}))
vi.mock('~/stores/community/hooks', () => ({ default: () => ({ slug: 'home' }) }))
vi.mock('~/stores/dsb/hooks', () => ({ default: () => ({}) }))

const createTicket = (innerId: number): TicketCardFieldsFragment => ({
  id: `ticket-${innerId}`,
  innerId,
  status: 'TODO',
  title: `Ticket ${innerId}`,
  digest: '',
  plannedStartAt: null,
  plannedEndAt: null,
  feedbackSummary: {
    sourceCount: 1,
    upvotesCount: 1,
    commentsCount: 2,
    views: 3,
    participation: { state: 'READY', participantsCount: 0, previewUsers: [] },
  },
})

describe('useKanbanTickets', () => {
  beforeEach(() => {
    mocks.statsBatch.mockClear()
    const entries = Array.from({ length: 205 }, (_, index) => createTicket(index + 1))
    mocks.kanban.mockImplementation((community: string) => ({
      queryKey: ['ticket', 'kanban', community],
      queryFn: async () => ({
        todo: {
          entries,
          pageInfo: {
            __typename: 'OffsetPageInfo',
            hasNextPage: false,
            hasPreviousPage: false,
            page: 1,
            size: 20,
            totalCount: entries.length,
            totalPages: 11,
          },
        },
        wip: { entries: [], pageInfo: { __typename: 'OffsetPageInfo' } },
        done: { entries: [], pageInfo: { __typename: 'OffsetPageInfo' } },
      }),
    }))
  })

  it('uses the server summary for both populated and empty cards', async () => {
    const first = createTicket(1)
    mocks.kanban.mockReturnValue({
      queryKey: ['ticket', 'source-sums'],
      queryFn: async () => ({
        todo: {
          entries: [
            {
              ...first,
              feedbackSummary: {
                ...first.feedbackSummary,
                sourceCount: 2,
                upvotesCount: 2,
                commentsCount: 4,
                views: 6,
              },
            },
            {
              ...createTicket(3),
              feedbackSummary: {
                ...first.feedbackSummary,
                sourceCount: 0,
                upvotesCount: 0,
                commentsCount: 0,
                views: 0,
              },
            },
          ],
          pageInfo: { page: 1 },
        },
      }),
    })
    const client = new QueryClient({ defaultOptions: { queries: { retry: false } } })
    const wrapper = ({ children }: { children: ReactNode }) =>
      createElement(QueryClientProvider, { client }, children)
    const { result } = renderHook(() => useKanbanTickets(), { wrapper })
    await waitFor(() => expect(result.current.todo.entries[0]?.stats.views).toBe(6))
    expect(result.current.todo.entries).toHaveLength(2)
    expect(result.current.todo.entries[0].content.feedbackSummary.sourceCount).toBe(2)
    expect(result.current.todo.entries[0].stats).toMatchObject({
      upvotesCount: 2,
      commentsCount: 4,
      views: 6,
    })
    expect(result.current.todo.entries[1].stats).toMatchObject({
      upvotesCount: 0,
      commentsCount: 0,
      views: 0,
    })
  })

  it('reads a full board without fetching Post stats from the browser', async () => {
    const client = new QueryClient({ defaultOptions: { queries: { retry: false } } })
    const wrapper = ({ children }: { children: ReactNode }) =>
      createElement(QueryClientProvider, { client }, children)
    const { result } = renderHook(() => useKanbanTickets(), { wrapper })

    await waitFor(() => expect(result.current.todo.entries).toHaveLength(205))
    expect(mocks.statsBatch).not.toHaveBeenCalled()
    expect(result.current.todo.entries[0].stats).toMatchObject({
      upvotesCount: 1,
      commentsCount: 2,
      views: 3,
    })
    expect(result.current.todo.entries[204].stats.views).toBe(3)
  })
})
