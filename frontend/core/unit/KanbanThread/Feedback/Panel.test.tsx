import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { fireEvent, render, screen, waitFor } from '@testing-library/react'
import type { PropsWithChildren } from 'react'

import { browserGraphQLRequest, GraphQLRequestError } from '~/graphql/client'
import {
  pagedTicketFeedbackParticipants,
  pagedTicketFeedbackSources,
} from '~/schemas/pages/ticketFeedback'

import Panel from './Panel'

vi.mock('~/graphql/client', async (importOriginal) => ({
  ...(await importOriginal<typeof import('~/graphql/client')>()),
  browserGraphQLRequest: vi.fn(),
}))
vi.mock('~/platform', () => ({
  Link: ({ children, href }: PropsWithChildren<{ href: string }>) => <a href={href}>{children}</a>,
}))
vi.mock('~/hooks/useTrans', () => ({
  default: () => ({
    t: (key: string, values?: { count: number }) => (values ? `${key} ${values.count}` : key),
  }),
}))
vi.mock('~/stores/account/hooks', () => ({ default: () => ({ accountScope: 'user:owner' }) }))
vi.mock('./salon', () => ({ default: () => ({}) }))

const api = vi.mocked(browserGraphQLRequest)
const ready = (participantsCount: number) => ({ state: 'READY', participantsCount })
const cursor = (endCursor: string | null) => ({
  __typename: 'CursorPageInfo',
  hasNextPage: endCursor !== null,
  endCursor,
})

const oneSource = {
  ticketFeedbackSources: {
    state: 'READY',
    totalCount: 1,
    entries: [
      {
        title: 'P1',
        sourceType: 'POST',
        sourceRef: '7',
        parentThread: 'POST',
        parentNumber: 7,
        canReadParticipants: true,
        participation: ready(1),
      },
    ],
    pageInfo: cursor(null),
  },
}

function openPanel() {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } })
  const close = vi.fn()
  const mounted = render(
    <QueryClientProvider client={client}>
      <Panel community='home' ticketNumber={5} title='A' onClose={close} />
    </QueryClientProvider>,
  )
  return { close, client, mounted }
}

beforeEach(() => {
  api.mockReset()
})

it('drills into a source and keeps the other row readable while its people are pending', async () => {
  api.mockImplementation(async (op, vars) => {
    if (op === pagedTicketFeedbackSources)
      return {
        ticketFeedbackSources: {
          state: 'READY',
          scopeParticipation: ready(5),
          totalCount: 2,
          pageInfo: cursor(null),
          entries: [
            {
              sourceType: 'POST',
              sourceRef: '7',
              parentThread: 'POST',
              parentNumber: 7,
              canReadParticipants: true,
              title: 'P1',
              commentsCount: 3,
              upvotesCount: 2,
              views: 90,
              participation: ready(4),
            },
            {
              sourceType: 'POST',
              sourceRef: '8',
              parentThread: 'POST',
              parentNumber: 8,
              canReadParticipants: false,
              title: 'P2',
              commentsCount: 1,
              upvotesCount: 1,
              views: 60,
              participation: { state: 'PENDING', participantsCount: null },
            },
          ],
        },
      }
    expect(op).toBe(pagedTicketFeedbackParticipants)
    expect(vars).toMatchObject({
      community: 'home',
      ticketNumber: 5,
      source: { sourceType: 'POST', sourceRef: '7' },
    })
    return {
      ticketFeedbackParticipants: {
        state: 'READY',
        totalCount: 4,
        entries: [
          {
            userRef: 'public-ref',
            login: 'zhou',
            nickname: 'Zhou',
            reasons: ['COMMENT', 'UPVOTE'],
          },
        ],
        pageInfo: cursor(null),
      },
    }
  })
  const { close } = openPanel()
  expect(await screen.findByText('ticket.card.source 2')).toBeTruthy()
  expect(screen.getByText('ticket.feedback.people 5')).toBeTruthy()
  expect(screen.getByRole('link', { name: 'P2' }).getAttribute('href')).toBe('/home/post/8')
  expect(screen.queryByText('ticket.feedback.people 0')).toBeNull()
  fireEvent.click(screen.getByRole('button', { name: 'ticket.feedback.people 4' }))
  expect(await screen.findByText('Zhou')).toBeTruthy()
  expect(screen.getByText('ticket.feedback.COMMENT · ticket.feedback.UPVOTE')).toBeTruthy()
  fireEvent.keyDown(screen.getByRole('dialog'), { key: 'Escape' })
  expect(close).toHaveBeenCalledOnce()
})

it('links a document comment by local number and withholds the roster control without its grant', async () => {
  api.mockResolvedValue({
    ticketFeedbackSources: {
      state: 'READY',
      totalCount: 1,
      pageInfo: cursor(null),
      entries: [
        {
          title: 'Doc comment',
          sourceType: 'COMMENT',
          sourceRef: 'opaque-ref',
          parentThread: 'DOC',
          parentNumber: 42,
          parentSlug: 'architecture',
          commentNumber: 8,
          canReadParticipants: false,
          participation: ready(3),
        },
      ],
    },
  })
  openPanel()
  expect(await screen.findByRole('link', { name: 'Doc comment' })).toHaveAttribute(
    'href',
    '/home/doc/42/architecture#comment-8',
  )
  expect(screen.getByText('ticket.feedback.people 3')).toBeVisible()
  expect(screen.queryByRole('button', { name: 'ticket.feedback.people 3' })).toBeNull()
  expect(api).toHaveBeenCalledTimes(1)
})

it('discards an expired member cursor and re-reads the first page', async () => {
  let opened = false
  api.mockImplementation(async (_op, vars) => {
    const args = vars as { pagi: { cursor: { after?: string } } }
    if (args.pagi.cursor.after) {
      opened = true
      throw new GraphQLRequestError(new Response(), [{ extensions: { code: 4203 } }])
    }
    return {
      ticketFeedbackParticipants: {
        state: 'READY',
        totalCount: 3,
        entries: [{ userRef: 'ref', login: opened ? 'fresh' : 'first', reasons: ['AUTHOR'] }],
        pageInfo: cursor('obsolete'),
      },
    }
  })
  api.mockResolvedValueOnce(oneSource)
  openPanel()
  fireEvent.click(await screen.findByRole('button', { name: 'ticket.feedback.person 1' }))
  fireEvent.click(await screen.findByRole('button', { name: 'ticket.feedback.next' }))
  expect(await screen.findByText('fresh')).toBeTruthy()
  expect(screen.queryByRole('button', { name: 'ticket.feedback.previous' })).toBeNull()
})

it('removes visible identities when a background refresh denies the scope', async () => {
  api
    .mockResolvedValueOnce(oneSource)
    .mockResolvedValueOnce({
      ticketFeedbackParticipants: {
        state: 'READY',
        totalCount: 1,
        entries: [{ userRef: 'ref', login: 'visible', reasons: ['COMMENT'] }],
        pageInfo: cursor(null),
      },
    })
    .mockRejectedValue(new GraphQLRequestError(new Response(null, { status: 403 }), []))
  const { client } = openPanel()
  fireEvent.click(await screen.findByRole('button', { name: 'ticket.feedback.person 1' }))
  expect(await screen.findByText('visible')).toBeTruthy()
  await client.refetchQueries()
  await waitFor(() => expect(screen.queryByText('visible')).toBeNull())
  let resume!: () => void
  api.mockImplementationOnce(async () => {
    await new Promise<void>((resolve) => {
      resume = resolve
    })
    return {
      ticketFeedbackParticipants: {
        state: 'READY',
        totalCount: 0,
        entries: [],
        pageInfo: cursor(null),
      },
    }
  })
  fireEvent.click(screen.getByRole('button', { name: 'ticket.feedback.retry' }))
  expect(screen.queryByText('visible')).toBeNull()
  resume()
  expect(await screen.findByText('ticket.feedback.people 0')).toBeTruthy()
})

it('drops hidden sources from an open Drawer while participation rebuilds and restores keyboard focus', async () => {
  const opener = document.createElement('button')
  document.body.appendChild(opener)
  opener.focus()
  const source = (sourceRef: string, title: string) => ({
    sourceType: 'POST',
    sourceRef,
    parentThread: 'POST',
    parentNumber: Number(sourceRef),
    canReadParticipants: true,
    title,
    upvotesCount: 1,
    commentsCount: 1,
    views: 1,
    participation: ready(1),
  })
  const sourcePage = (visible: boolean) => ({
    ticketFeedbackSources: {
      state: 'READY',
      scopeParticipation: visible ? ready(2) : { state: 'PENDING', participantsCount: null },
      totalCount: visible ? 2 : 1,
      pageInfo: cursor(null),
      entries: [
        ...(visible ? [source('7', 'Removed source')] : []),
        source('8', 'Remaining source'),
      ],
    },
  })
  api.mockResolvedValueOnce(sourcePage(true)).mockResolvedValue(sourcePage(false))
  const { close, client, mounted } = openPanel()
  const removed = await screen.findByRole('link', { name: 'Removed source' })
  removed.focus()
  await client.refetchQueries()
  await waitFor(() => expect(screen.queryByRole('link', { name: 'Removed source' })).toBeNull())
  expect(screen.queryByRole('button', { name: 'ticket.feedback.people 2' })).toBeNull()
  expect(screen.getByRole('status')).toHaveTextContent('ticket.feedback.pending')
  expect(screen.getByRole('link', { name: 'Remaining source' })).toBeTruthy()
  fireEvent.keyDown(document.body, { key: 'Tab' })
  expect(screen.getByRole('button', { name: 'ticket.feedback.close' })).toHaveFocus()
  fireEvent.keyDown(document.activeElement!, { key: 'Tab', shiftKey: true })
  expect(screen.getByRole('button', { name: 'ticket.feedback.person 1' })).toHaveFocus()
  fireEvent.keyDown(document.activeElement!, { key: 'Escape' })
  expect(close).toHaveBeenCalledOnce()
  mounted.unmount()
  expect(opener).toHaveFocus()
  opener.remove()
})
