import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { act, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { print } from 'graphql'

import { GraphQLRequestError } from '~/graphql/client'

import MentionsGraph from './index'

const state = vi.hoisted(() => ({ request: vi.fn(), accountScope: 'user:first' }))
vi.mock('~/stores/account/hooks', () => ({ default: () => ({ accountScope: state.accountScope }) }))

vi.mock('~/graphql/client', async (importOriginal) => ({
  ...(await importOriginal<typeof import('~/graphql/client')>()),
  browserGraphQLRequest: state.request,
  MENTIONS_GRAPH_CONTENT_CHANGE: 'groupher:mentions-graph-content-change',
}))
vi.mock('~/hooks/useTrans', () => ({ default: () => ({ t: (key: string) => key, locale: 'en' }) }))

const focus = { type: 'POST' as const, articleInnerId: '1' }

// jsdom 31 resolves an SVG node's <title> into the accessibility tree, so the graph
// anchors and the link list both expose the node title; assertions target the list.
const graphLinks = () => within(screen.getByRole('list', { name: 'mentions_graph.links' }))

function page() {
  const focusNode = {
    id: 'focus',
    type: 'POST',
    status: 'READABLE',
    title: 'Source',
    url: '/home/post/1',
    locator: focus,
    canOpen: true,
  }
  const targetNode = {
    ...focusNode,
    id: 'target',
    title: 'Target',
    url: '/home/post/2',
    locator: { type: 'POST', articleInnerId: '2', commentInnerId: null },
  }

  return {
    nodes: [focusNode, targetNode],
    edges: [{ id: 'edge', from: 'focus', to: 'target', occurrencesCount: 1 }],
    hasNextPage: false,
    endCursor: null as string | null,
  }
}

it('loads one first-page request only when the Mentions view mounts', async () => {
  state.request.mockReset().mockResolvedValue({ mentionsGraph: page() })
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } })

  render(
    <QueryClientProvider client={client}>
      <MentionsGraph community='home' focus={focus} />
    </QueryClientProvider>,
  )

  await waitFor(() => expect(screen.getByText('mentions_graph.complete')).toBeInTheDocument())
  const relation = screen.getByRole('listitem')
  expect(within(relation).getByRole('link', { name: 'Source' })).toBeInTheDocument()
  expect(within(relation).getByRole('link', { name: 'Target' })).toBeInTheDocument()
  const pageRequest = state.request.mock.calls.find(([document]) =>
    print(document).includes('query PagedMentionsGraph'),
  )
  expect(pageRequest).toBeDefined()
  expect(state.request).toHaveBeenCalledTimes(1)
  expect(pageRequest?.[1]).toEqual({
    community: 'home',
    focus,
    after: null,
    first: 20,
  })
})

it('keeps both direct relationship pages after loading more', async () => {
  state.request.mockReset().mockImplementation(async (_document, variables) => {
    const result = page()
    if (variables.after) {
      result.nodes[1].id = 'second-target'
      result.nodes[1].title = 'Second target'
      result.edges[0].id = 'second-edge'
      result.edges[0].to = 'second-target'
    } else {
      result.hasNextPage = true
      result.endCursor = 'next-page'
    }
    return { mentionsGraph: result }
  })
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } })
  render(
    <QueryClientProvider client={client}>
      <MentionsGraph community='home' focus={focus} />
    </QueryClientProvider>,
  )

  fireEvent.click(await screen.findByRole('button', { name: 'mentions_graph.more' }))
  await graphLinks().findByRole('link', { name: 'Second target' })
  expect(graphLinks().getByRole('link', { name: 'Target' })).toBeInTheDocument()
  expect(screen.getAllByRole('listitem')).toHaveLength(2)
  expect(screen.queryByRole('button', { name: 'mentions_graph.more' })).not.toBeInTheDocument()
})

it('renders an existence-only placeholder without a privileged link', async () => {
  const result = page()
  result.nodes[1] = {
    ...result.nodes[1],
    status: 'UNAVAILABLE',
    title: '',
    url: '',
    canOpen: false,
  }
  state.request.mockReset().mockResolvedValue({ mentionsGraph: result })
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } })
  render(
    <QueryClientProvider client={client}>
      <MentionsGraph community='home' focus={focus} />
    </QueryClientProvider>,
  )
  await screen.findByText('mentions_graph.complete')
  expect(graphLinks().queryByRole('link', { name: /unavailable/ })).not.toBeInTheDocument()
  expect(screen.queryByText('Target')).not.toBeInTheDocument()
})

it('hides cached graph data after a non-recoverable page error and retries from the first page', async () => {
  let firstPages = 0
  let cursorCalls = 0
  state.request.mockReset().mockImplementation(async (_document, variables) => {
    if (variables.after) {
      cursorCalls++
      throw new GraphQLRequestError(Response.json({}), [
        { message: 'denied', extensions: { code: 4549 } },
      ])
    }
    firstPages++
    const result = page()
    result.hasNextPage = firstPages === 1
    result.endCursor = firstPages === 1 ? 'old-cursor' : null
    return { mentionsGraph: result }
  })
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } })
  const { unmount } = render(
    <QueryClientProvider client={client}>
      <MentionsGraph community='home' focus={focus} />
    </QueryClientProvider>,
  )
  try {
    fireEvent.click(await screen.findByRole('button', { name: 'mentions_graph.more' }))
    await screen.findByText('mentions_graph.failed')
    expect(graphLinks().queryByRole('link', { name: 'Target' })).not.toBeInTheDocument()
    expect(cursorCalls).toBe(1)
    fireEvent.click(screen.getByRole('button', { name: 'mentions_graph.recheck' }))
    await waitFor(() => expect(firstPages).toBe(2))
    expect(graphLinks().getByRole('link', { name: 'Target' })).toBeInTheDocument()
    expect(cursorCalls).toBe(1)
  } finally {
    unmount()
    client.clear()
  }
})

it('cancels the graph request when the Mentions view unmounts', async () => {
  state.request.mockReset().mockImplementation(() => new Promise(() => {}))
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } })
  const { unmount } = render(
    <QueryClientProvider client={client}>
      <MentionsGraph community='home' focus={focus} />
    </QueryClientProvider>,
  )

  try {
    await waitFor(() => expect(state.request).toHaveBeenCalled())
    await act(async () => unmount())
    expect(state.request.mock.calls[0][2]?.signal?.aborted).toBe(true)
  } finally {
    client.clear()
  }
})

it('starts one fresh focus page when the Community changes', async () => {
  state.request.mockReset().mockResolvedValue({ mentionsGraph: page() })
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } })
  const { rerender, unmount } = render(
    <QueryClientProvider client={client}>
      <MentionsGraph community='home' focus={focus} />
    </QueryClientProvider>,
  )
  try {
    await graphLinks().findByRole('link', { name: 'Target' })
    rerender(
      <QueryClientProvider client={client}>
        <MentionsGraph community='another' focus={focus} />
      </QueryClientProvider>,
    )
    await waitFor(() =>
      expect(state.request.mock.calls.some(([, input]) => input.community === 'another')).toBe(
        true,
      ),
    )
    const newPages = state.request.mock.calls.filter(
      ([document, input]) =>
        input.community === 'another' && print(document).includes('query PagedMentionsGraph'),
    )
    expect(newPages).toHaveLength(1)
    expect(newPages[0][1].after).toBeNull()
  } finally {
    unmount()
    client.clear()
  }
})

it('keeps a shared request alive until its final mounted observer leaves', async () => {
  state.request.mockReset().mockImplementation(() => new Promise(() => {}))
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } })
  const { rerender, unmount } = render(
    <QueryClientProvider client={client}>
      <MentionsGraph key='first' community='home' focus={focus} />
      <MentionsGraph key='second' community='home' focus={focus} />
    </QueryClientProvider>,
  )
  try {
    await waitFor(() => expect(state.request).toHaveBeenCalledTimes(1))
    const pageRequest = state.request.mock.calls.find(([document]) =>
      print(document).includes('query PagedMentionsGraph'),
    )
    const signal = pageRequest?.[2].signal
    rerender(
      <QueryClientProvider client={client}>
        <MentionsGraph key='second' community='home' focus={focus} />
      </QueryClientProvider>,
    )
    expect(signal.aborted).toBe(false)
    unmount()
    expect(signal.aborted).toBe(true)
  } finally {
    client.clear()
  }
})

it('clears the previous graph while a permission check is pending and after denial', async () => {
  state.request
    .mockReset()
    .mockResolvedValueOnce({ mentionsGraph: page() })
    .mockRejectedValueOnce(
      new GraphQLRequestError(Response.json({}), [
        { message: 'denied', extensions: { code: 4549 } },
      ]),
    )
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } })
  render(
    <QueryClientProvider client={client}>
      <MentionsGraph community='home' focus={focus} />
    </QueryClientProvider>,
  )
  await graphLinks().findByRole('link', { name: 'Target' })
  await act(async () => {
    window.dispatchEvent(new Event('groupher:mentions-graph-content-change'))
  })
  await screen.findByText('mentions_graph.failed')
  expect(graphLinks().queryByRole('link', { name: 'Target' })).not.toBeInTheDocument()
})

it('isolates another account while the new graph is pending', async () => {
  state.request
    .mockReset()
    .mockResolvedValueOnce({ mentionsGraph: page() })
    .mockImplementationOnce(() => new Promise(() => {}))
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } })
  const component = (
    <QueryClientProvider client={client}>
      <MentionsGraph community='home' focus={focus} />
    </QueryClientProvider>
  )
  const { rerender, unmount } = render(component)
  await graphLinks().findByRole('link', { name: 'Target' })
  state.accountScope = 'user:second'
  try {
    rerender(
      <QueryClientProvider client={client}>
        <MentionsGraph community='home' focus={focus} />
      </QueryClientProvider>,
    )
    await waitFor(() => expect(state.request).toHaveBeenCalledTimes(2))
    expect(graphLinks().queryByRole('link', { name: 'Target' })).not.toBeInTheDocument()
  } finally {
    state.accountScope = 'user:first'
    unmount()
    client.clear()
  }
})

it('selects a comment by the public parent and comment numbers', async () => {
  const comment = { type: 'COMMENT', articleInnerId: '1', commentInnerId: '9' }
  state.request.mockReset().mockImplementation(async (document) =>
    print(document).includes('query MentionsGraphArticleComments')
      ? {
          mentionsGraphArticleComments: {
            comments: [comment],
            hasNextPage: false,
            endCursor: null,
          },
        }
      : { mentionsGraph: page() },
  )
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } })
  const onSelect = vi.fn()
  render(
    <QueryClientProvider client={client}>
      <MentionsGraph community='home' focus={focus} articleFocus={focus} onFocusChange={onSelect} />
    </QueryClientProvider>,
  )
  fireEvent.click(screen.getByRole('button', { name: 'mentions_graph.comments.title' }))
  fireEvent.click(await screen.findByRole('button', { name: 'mentions_graph.comments.item' }))
  expect(onSelect).toHaveBeenCalledWith(comment)
})
