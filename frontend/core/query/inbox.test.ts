import { QueryClient } from '@tanstack/react-query'
import { describe, expect, it, vi } from 'vitest'

import { browserGraphQLRequest } from '~/graphql/client'

import { confirmInbox, confirmInboxStream, inboxKey, inboxPage, inboxSummary } from './inbox'

vi.mock('~/graphql/client', () => ({ browserGraphQLRequest: vi.fn() }))
vi.mock('~/graphql/authoring', () => ({ graphql: (source: string) => source }))

describe('Viewer inbox', () => {
  it('continues a pending scan with the exact opaque cursor and no account identity in variables', async () => {
    const client = new QueryClient()
    const request = vi.mocked(browserGraphQLRequest)
    request.mockResolvedValueOnce({
      pagedNotifications: { entries: [], pending: true, continuation: 'cursor' },
    })
    const page = inboxPage('viewer-a', 'NOTIFICATION', 10)
    const data = await client.fetchInfiniteQuery(page)
    expect(data.pages[0].pending).toBe(true)
    expect(page.getNextPageParam?.(data.pages[0], data.pages, null, [null])).toBe('cursor')
    expect(request.mock.calls[0][1]).toEqual({ pagi: { cursor: { first: 10, after: null } } })
    expect(request.mock.calls[0][2]).toMatchObject({ accountScope: 'viewer-a' })
    expect(inboxPage('viewer-b', 'NOTIFICATION', 10).queryKey).not.toEqual(page.queryKey)
  })

  it('invalidates only the signed-in account after a complete or pending read', async () => {
    const client = new QueryClient()
    const request = vi.mocked(browserGraphQLRequest)
    const summary = inboxSummary('viewer-a').queryKey
    const other = inboxSummary('viewer-b').queryKey
    const page = inboxPage('viewer-a', 'MENTION', 20).queryKey
    client.setQueryData(summary, { unreadTotalCount: 3 })
    client.setQueryData(other, { unreadTotalCount: 4 })
    client.setQueryData(page, { pages: [], pageParams: [] })
    request.mockResolvedValueOnce({ markRead: { affectedCount: 1, state: 'COMPLETE' } })
    await confirmInbox(client, 'viewer-a', 'opaque')
    expect(request.mock.calls[0][1]).toEqual({ reference: 'opaque' })
    expect(client.getQueryState(summary)?.isInvalidated).toBe(true)
    expect(client.getQueryState(page)?.isInvalidated).toBe(true)
    expect(client.getQueryState(other)?.isInvalidated).toBe(false)

    request.mockResolvedValueOnce({ markReadAll: { affectedCount: 500, state: 'PENDING' } })
    const result = await confirmInboxStream(client, 'viewer-a', 'MENTION', 'operation')
    expect(result.state).toBe('PENDING')
    expect(request.mock.calls[1][1]).toEqual({ type: 'MENTION', operationRef: 'operation' })
  })

  it('clears the signed-in inbox on a partial result and preserves the result on replay', async () => {
    const client = new QueryClient()
    const request = vi.mocked(browserGraphQLRequest)
    const summary = inboxSummary('viewer-a').queryKey
    const page = inboxPage('viewer-a', 'NOTIFICATION', 10).queryKey
    const other = inboxSummary('viewer-b').queryKey
    const partial = { state: 'PARTIAL', affectedCount: 500 }
    client.setQueryData(summary, { unreadTotalCount: 1 })
    client.setQueryData(page, {
      pages: [{ entries: [{ readRef: 'revoked' }] }],
      pageParams: [null],
    })
    client.setQueryData(other, { unreadTotalCount: 4 })
    request
      .mockResolvedValueOnce({ markReadAll: partial })
      .mockResolvedValueOnce({ markReadAll: partial })

    for (let attempt = 0; attempt < 2; attempt++) {
      await expect(
        confirmInboxStream(client, 'viewer-a', 'NOTIFICATION', 'same-op'),
      ).resolves.toEqual(partial)
    }

    expect(client.getQueryData(summary)).toBeUndefined()
    expect(client.getQueryData(page)).toBeUndefined()
    expect(client.getQueryData(other)).toEqual({ unreadTotalCount: 4 })
    for (const [, variables] of request.mock.calls) {
      expect(variables).toEqual({ type: 'NOTIFICATION', operationRef: 'same-op' })
    }
  })

  it('rejects an incomplete scan without a continuation instead of treating it as empty', async () => {
    const client = new QueryClient({ defaultOptions: { queries: { retry: false } } })
    vi.mocked(browserGraphQLRequest).mockResolvedValueOnce({
      pagedMentions: { entries: [], pending: true, continuation: null },
    })
    await expect(client.fetchInfiniteQuery(inboxPage('viewer-a', 'MENTION', 20))).rejects.toThrow(
      'Inbox unavailable',
    )
  })

  it('does not substitute an empty inbox for a missing authorized summary', async () => {
    const client = new QueryClient({ defaultOptions: { queries: { retry: false } } })
    vi.mocked(browserGraphQLRequest).mockResolvedValueOnce({ me: null })
    await expect(client.fetchQuery(inboxSummary('viewer-a'))).rejects.toThrow('Inbox unavailable')
  })
})
