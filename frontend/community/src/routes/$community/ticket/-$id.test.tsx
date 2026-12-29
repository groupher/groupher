import { communityQueries } from '@community/query/queries'
import { describe, expect, it, vi } from 'vitest'

import { Route } from './$id'

vi.mock('@community/query/queries', () => ({
  communityQueries: {
    ticket: vi.fn(() => ({ queryKey: ['ticket'] })),
    stats: vi.fn((_queryClient, community, thread, innerIds) => ({
      queryKey: ['ticket-source-stats', community, thread, innerIds],
    })),
  },
}))

describe('Ticket detail loader', () => {
  it('uses the server-projected feedback summary without fetching source Post stats', async () => {
    const sources = Array.from({ length: 205 }, (_, index) => ({ innerId: index + 1 }))
    const feedbackSummary = {
      sourceCount: 205,
      upvotesCount: 205,
      commentsCount: 410,
      views: 615,
      participation: {
        state: 'READY',
        participantsCount: 85,
        membershipRevision: '4',
        previewUsers: [],
      },
    }
    const ticket = { sources, title: 'Ticket detail', feedbackSummary }
    const queryClient = {
      fetchQuery: vi.fn(async () => ticket),
      ensureQueryData: vi.fn(),
    }
    const load = Route.options.loader as unknown as (input: {
      context: { queryClient: typeof queryClient }
      params: { community: string; id: string }
    }) => Promise<{ ticket: typeof ticket; restricted: null }>

    const result = await load({
      context: { queryClient },
      params: { community: 'community', id: '7' },
    })

    expect(communityQueries.ticket).toHaveBeenCalledWith('community', 7)
    expect(queryClient.fetchQuery).toHaveBeenCalledExactlyOnceWith({
      queryKey: ['ticket'],
      staleTime: 0,
    })
    expect(communityQueries.stats).not.toHaveBeenCalled()
    expect(queryClient.ensureQueryData).not.toHaveBeenCalled()
    expect(result).toEqual({ ticket, restricted: null })
    expect(result.ticket.feedbackSummary).toEqual(feedbackSummary)
  })
})
