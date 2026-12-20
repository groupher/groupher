import { QueryClient } from '@tanstack/react-query'
import { fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterAll, beforeAll, beforeEach, expect, it, vi } from 'vitest'

import { GraphQLRequestError, browserGraphQLRequest } from '~/graphql/client'
import { makeStoreWrapper } from '~/hooks/__test__/makeStoreWrapper'

import ApiObservations from './ApiObservations'
import { platformApiEvents } from './queries'

const { clock } = vi.hoisted(() => ({
  clock: { day: '2026-12-18', now: Date.parse('2026-12-18T15:59:00Z') },
}))
vi.mock('./useMonitorClock', () => ({ default: () => ({ ...clock }) }))
beforeEach(() => {
  clock.day = '2026-12-18'
})

vi.mock('~/graphql/client', async (original) => ({
  ...(await original<typeof import('~/graphql/client')>()),
  browserGraphQLRequest: vi.fn(),
}))
vi.mock('~/hooks/useTrans', () => ({ default: () => ({ locale: 'en', t: (key: string) => key }) }))
vi.mock('~/stores/account/hooks', () => ({ default: () => ({ accountScope: 'test-account' }) }))
vi.mock('~/hooks/useGate', () => ({ default: () => ({ can: () => true, loading: false }) }))
beforeAll(() =>
  vi.stubGlobal(
    'ResizeObserver',
    class {
      observe() {}
      unobserve() {}
      disconnect() {}
    },
  ),
)
afterAll(() => vi.unstubAllGlobals())

it.each(['api_snapshot_changed', 'invalid_api_cursor', 'invalid_api_snapshot'])(
  'returns an expired API page to the first page (%s)',
  async (code) => {
    vi.mocked(browserGraphQLRequest).mockImplementation(async (document) => {
      if (document === platformApiEvents)
        throw new GraphQLRequestError(new Response(), [{ extensions: { code } }])
      return { platformApiStats: null } as never
    })
    const change = vi.fn()
    const view = render(
      <ApiObservations
        search={{ view: 'records', cursor: 'expired-page', status: 200 }}
        onSearch={change}
      />,
      {
        wrapper: makeStoreWrapper({
          queryClient: new QueryClient({ defaultOptions: { queries: { retry: false } } }),
        }),
      },
    )
    fireEvent.click(
      await screen.findByRole('button', { name: 'monitor.listSnapshotChanged · monitor.retry' }),
    )
    expect(change).toHaveBeenCalledWith(
      expect.objectContaining({ cursor: undefined, status: 200, view: 'records' }),
    )
    view.unmount()
  },
)

it('retries an ordinary API network failure at the same cursor', async () => {
  const requests = vi.fn()
  vi.mocked(browserGraphQLRequest).mockImplementation(async (document, variables) => {
    if (document === platformApiEvents) {
      requests(variables)
      throw new Error('offline')
    }
    return { platformApiStats: null } as never
  })
  const change = vi.fn()
  const view = render(
    <ApiObservations search={{ view: 'records', cursor: 'same-page' }} onSearch={change} />,
    {
      wrapper: makeStoreWrapper({
        queryClient: new QueryClient({ defaultOptions: { queries: { retry: false } } }),
      }),
    },
  )
  fireEvent.click(await screen.findByRole('button', { name: 'monitor.queryError · monitor.retry' }))
  await waitFor(() => expect(requests).toHaveBeenCalledTimes(2))
  expect(requests.mock.lastCall?.[0]).toMatchObject({ cursor: 'same-page' })
  expect(change).not.toHaveBeenCalled()
  view.unmount()
})

it.each([undefined, '2026-12-10'])(
  'rolls the automatic API day at midnight but preserves an explicit historical day (%s)',
  async (day) => {
    vi.mocked(browserGraphQLRequest).mockResolvedValue({
      platformApiStats: null,
      pagedPlatformApiEvents: { total: 0, entries: [], hasNextPage: false, endCursor: null },
    } as never)
    const change = vi.fn()
    const search = {
      view: 'records' as const,
      day,
      cursor: 'old-page',
      recordTrail: [{ id: '203', type: 'DECISIONS' as const }],
      status: 200,
    }
    const wrapper = makeStoreWrapper({
      queryClient: new QueryClient({ defaultOptions: { queries: { retry: false } } }),
    })
    const view = render(<ApiObservations search={search} onSearch={change} />, { wrapper })
    clock.now += 60_000
    view.rerender(<ApiObservations search={search} onSearch={change} />)
    expect(change).not.toHaveBeenCalled()
    clock.day = '2026-12-19'
    view.rerender(<ApiObservations search={search} onSearch={change} />)
    if (day) expect(change).not.toHaveBeenCalled()
    else
      await waitFor(() =>
        expect(change).toHaveBeenCalledWith(
          expect.objectContaining({ cursor: undefined, recordTrail: undefined, status: 200 }),
        ),
      )
    view.unmount()
  },
)
