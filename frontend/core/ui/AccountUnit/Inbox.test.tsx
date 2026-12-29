import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { act, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { expect, it, vi } from 'vitest'

import { browserGraphQLRequest } from '~/graphql/client'
import { inboxDetail, inboxKey } from '~/query/inbox'
import { inboxOperationKey } from '~/query/inboxOperation'

import Inbox from './Inbox'

vi.mock('./salon/inbox', () => ({ default: () => ({}) }))
vi.mock('~/platform', () => ({ Link: 'a' }))
vi.mock('~/stores/account/useAccountRequest', () => ({
  default: () => () => ({ accountScope: 'a', signal: new AbortController().signal }),
}))
vi.mock('~/hooks/useTrans', () => ({ default: () => ({ t: (key: string) => key }) }))
vi.mock('~/ui/Modal', () => ({
  default: ({ children }: { children: React.ReactNode }) => children,
}))
vi.mock('~/graphql/client', () => ({ browserGraphQLRequest: vi.fn() }))
vi.mock('~/graphql/authoring', () => ({ graphql: (source: string) => source }))

it('hides revoked details during revalidation and never reuses them across accounts', async () => {
  const request = vi.mocked(browserGraphQLRequest)
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } })
  const entry = { id: '7', read: true, actorCount: 1, activityAt: '2026-12-01' }
  const detail = {
    ...entry,
    actor: { nickname: 'Ada', login: 'ada' },
    title: 'Visible',
    url: '/c/post/1',
  }
  let allowed = true
  request.mockImplementation(async (query, variables, options) => {
    if (String(query).includes('ViewerMailbox')) return { me: { mailbox: { unreadTotalCount: 0 } } }
    if (String(query).includes('MailboxDetail')) {
      expect(variables).toEqual({ id: '7' })
      if (!allowed || options?.accountScope !== 'a') throw new Error('Revoked')
      return { mailboxDetail: detail }
    }
    return { pagedNotifications: { entries: [entry], pending: false, continuation: null } }
  })
  const view = (scope: string) => (
    <QueryClientProvider client={client}>
      <Inbox key={scope} scope={scope} onClose={() => {}} />
    </QueryClientProvider>
  )
  const ui = render(view('a'))
  fireEvent.click(await screen.findByText(/inbox.notification ·/))
  expect(await screen.findByText('Visible')).toHaveAttribute('href', detail.url)
  expect(screen.getByText('Ada · @ada')).toBeTruthy()
  allowed = false
  await act(async () => {
    await client.refetchQueries({ queryKey: inboxDetail('a', '7').queryKey })
  })
  await screen.findByText('inbox.unavailable')
  expect(client.getQueryData(inboxDetail('a', '7').queryKey)).toBeNull()
  expect(screen.queryByText('Visible')).toBeNull()
  expect(screen.queryByText('Ada · @ada')).toBeNull()
  allowed = true
  await act(async () => {
    await client.refetchQueries({ queryKey: inboxDetail('a', '7').queryKey })
  })
  await screen.findByText('Visible')
  ui.rerender(view('b'))
  expect(screen.queryByText('Visible')).toBeNull()
  fireEvent.click(await screen.findByText(/inbox.notification ·/))
  await screen.findByText('inbox.unavailable')
  expect(screen.queryByText('Visible')).toBeNull()
})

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
      return {
        markReadAll: { state: ['PENDING', 'PARTIAL', 'COMPLETE'][count - 1], affectedCount: 4 },
      }
    }
    const after = (variables as { pagi: { cursor: { after: string | null } } }).pagi.cursor.after
    if (name.includes('PagedMentions')) {
      return { pagedMentions: { entries: [], pending: false, continuation: null } }
    }
    const next = options?.accountScope === 'a' && !after
    return {
      pagedNotifications: {
        entries: after ? [entry, { ...entry, id: 'b', activityType: null, readRef: null }] : [],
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
  await screen.findByText('inbox.scanning')
  fireEvent.click(await screen.findByText('inbox.more'))
  await screen.findByText(/inbox.reply/)
  expect(screen.getByText(/inbox.notification ·/)).toBeTruthy()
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
  ui.rerender(<></>)
  ui.rerender(view('a'))
  const resume = await screen.findByText('inbox.resume')
  fireEvent.click(screen.getByText('inbox.mentions'))
  await screen.findByText('inbox.all')
  fireEvent.click(screen.getByText('inbox.notifications'))
  await screen.findByText('inbox.resume')
  fireEvent.click(resume)
  await screen.findByText('inbox.partial')
  expect(sessionStorage.getItem(inboxOperationKey('a', 'NOTIFICATION'))).toBeNull()
  const fresh = screen.getByText('inbox.all')
  fireEvent.click(fresh)
  await waitFor(() => expect(fresh).not.toBeDisabled())
  const reads = request.mock.calls.filter(([doc]) => String(doc).includes('MarkReadAll'))
  expect(reads).toHaveLength(3)
  expect(reads[2][1]).not.toEqual(reads[0][1])
  expect(reads[0][1]).toEqual(reads[1][1])
  ui.rerender(view('b'))
  await screen.findByText('inbox.empty')
  expect(screen.queryByText('inbox.mark')).toBeNull()
  client.clear()
})

it('revalidates both streams after remote reads and hides revoked data until a fresh page succeeds', async () => {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } })
  const request = vi.mocked(browserGraphQLRequest)
  let revoked = false
  let read = false
  request.mockImplementation(async (query) => {
    const name = String(query)
    if (name.includes('ViewerMailbox')) {
      return {
        me: { mailbox: { unreadTotalCount: read ? 0 : 1, unreadMentionsCount: read ? 0 : 1 } },
      }
    }
    if (revoked) throw new Error('Inbox unavailable')
    const entries = [
      {
        id: 'visible',
        activityType: null,
        actorCount: 1,
        activityAt: '2026-12-01',
        read,
        readRef: read ? null : 'original',
      },
    ]
    return name.includes('PagedMentions')
      ? { pagedMentions: { entries, pending: false, continuation: null } }
      : { pagedNotifications: { entries: [], pending: false, continuation: null } }
  })
  render(
    <QueryClientProvider client={client}>
      <Inbox scope='a' onClose={() => {}} />
    </QueryClientProvider>,
  )
  fireEvent.click(screen.getByText('inbox.mentions'))
  await screen.findByText('inbox.mark')
  read = true
  await act(async () => {
    await client.refetchQueries({ queryKey: inboxKey('a') })
  })
  await screen.findByText('inbox.read')
  expect(screen.queryByText('inbox.mark')).toBeNull()
  revoked = true
  await act(async () => {
    await client.refetchQueries({ queryKey: inboxKey('a') })
  })
  await screen.findByText('inbox.retry')
  expect(screen.queryByText('inbox.read')).toBeNull()
  revoked = false
  fireEvent.click(screen.getByText('inbox.retry'))
  await screen.findByText('inbox.read')
  expect(
    request.mock.calls
      .filter(([query]) => String(query).includes('PagedMentions'))
      .every(
        ([, variables]) =>
          JSON.stringify(variables) ===
          JSON.stringify({ pagi: { cursor: { first: 20, after: null } } }),
      ),
  ).toBe(true)
  client.clear()
})

it('offers a retry from the first page when the inbox is temporarily unavailable', async () => {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } })
  const request = vi.mocked(browserGraphQLRequest)
  request.mockClear()
  let unavailable = true
  request.mockImplementation(async (query) => {
    if (String(query).includes('ViewerMailbox')) {
      return {
        me: { mailbox: { unreadTotalCount: 0, unreadNotificationsCount: 0 } },
      }
    }

    if (unavailable) throw new Error('Inbox unavailable')
    return { pagedNotifications: { entries: [], pending: false, continuation: null } }
  })

  render(
    <QueryClientProvider client={client}>
      <Inbox scope='a' onClose={() => {}} />
    </QueryClientProvider>,
  )

  const retry = await screen.findByRole('button', { name: 'inbox.retry' })
  expect(screen.getByRole('alert')).toHaveTextContent('inbox.error')
  expect(screen.getByRole('button', { name: 'inbox.all' })).toBeDisabled()
  expect(screen.queryByText('inbox.empty')).toBeNull()

  unavailable = false
  fireEvent.click(retry)

  await screen.findByText('inbox.empty')
  expect(screen.queryByRole('alert')).toBeNull()
  expect(
    request.mock.calls
      .filter(([query]) => String(query).includes('PagedNotifications'))
      .map(([, variables]) => variables),
  ).toEqual([
    { pagi: { cursor: { first: 20, after: null } } },
    { pagi: { cursor: { first: 20, after: null } } },
  ])
  client.clear()
})

it('resumes the saved bulk read after remount even while the list is unavailable', async () => {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } })
  const request = vi.mocked(browserGraphQLRequest)
  const key = inboxOperationKey('a', 'NOTIFICATION')
  const operations: unknown[] = []
  let reading = false
  request.mockImplementation(async (query, variables) => {
    const name = String(query)
    if (name.includes('ViewerMailbox')) return { me: { mailbox: { unreadTotalCount: 1 } } }
    if (name.includes('MarkReadAll')) {
      operations.push(variables)
      reading = true
      return {
        markReadAll: {
          state: operations.length === 1 ? 'PENDING' : 'COMPLETE',
          affectedCount: 501,
        },
      }
    }
    if (reading) throw new Error('Inbox unavailable during bulk read')
    return { pagedNotifications: { entries: [], pending: false, continuation: null } }
  })
  const view = () => (
    <QueryClientProvider client={client}>
      <Inbox scope='a' onClose={() => {}} />
    </QueryClientProvider>
  )
  const ui = render(view())
  try {
    await screen.findByText('inbox.empty')
    fireEvent.click(screen.getByRole('button', { name: 'inbox.all' }))
    await screen.findByRole('alert')
    const operation = sessionStorage.getItem(key)
    expect(operation).toBeTruthy()
    await waitFor(() => expect(screen.getByRole('button', { name: 'inbox.resume' })).toBeEnabled())

    ui.rerender(<></>)
    client.clear()
    ui.rerender(view())
    await screen.findByRole('alert')
    expect(sessionStorage.getItem(key)).toBe(operation)
    const resume = screen.getByRole('button', { name: 'inbox.resume' })
    expect(resume).toBeEnabled()
    fireEvent.click(resume)

    await waitFor(() => expect(sessionStorage.getItem(key)).toBeNull())
    expect(operations).toHaveLength(2)
    expect(operations[1]).toEqual(operations[0])
    expect(screen.getByRole('button', { name: 'inbox.all' })).toBeDisabled()
  } finally {
    ui.unmount()
    client.clear()
    sessionStorage.removeItem(key)
  }
})

it('reads the selected display when mentions and notifications share a display ID', async () => {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } })
  const reads: string[] = []
  vi.mocked(browserGraphQLRequest).mockImplementation(async (query, variables) => {
    const operation = String(query)
    if (operation.includes('ViewerMailbox')) {
      return { me: { mailbox: { unreadTotalCount: 2 - reads.length } } }
    }
    if (operation.includes('MarkRead(')) {
      const { reference } = variables as { reference: string }
      reads.push(reference)
      return { markRead: { state: 'COMPLETE', affectedCount: 1 } }
    }
    const mention = operation.includes('PagedMentions')
    const readRef = mention ? 'mention-ref' : 'notice-ref'
    const page = {
      entries: [
        {
          id: 'shared',
          activityAt: '2026-12-01',
          activityType: null,
          actorCount: 1,
          read: reads.includes(readRef),
          readRef,
        },
      ],
      pending: false,
      continuation: null,
    }
    return mention ? { pagedMentions: page } : { pagedNotifications: page }
  })
  const ui = render(
    <QueryClientProvider client={client}>
      <Inbox scope='a' onClose={() => {}} />
    </QueryClientProvider>,
  )
  try {
    await screen.findByText('inbox.mark')
    fireEvent.click(screen.getByText('inbox.mentions'))
    await screen.findByText(/inbox.mentions ·/)
    fireEvent.click(screen.getByText('inbox.mark'))
    await screen.findByText('inbox.read')
    expect(reads).toEqual(['mention-ref'])

    fireEvent.click(screen.getByText('inbox.notifications'))
    fireEvent.click(await screen.findByText('inbox.mark'))
    await screen.findByText('inbox.read')
    expect(reads).toEqual(['mention-ref', 'notice-ref'])
  } finally {
    ui.unmount()
    client.clear()
  }
})
