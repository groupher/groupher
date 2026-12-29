import { QueryClient } from '@tanstack/react-query'
import { fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { useState } from 'react'
import { afterAll, beforeAll, expect, test, vi } from 'vitest'

import { browserGraphQLRequest } from '~/graphql/client'
import { makeStoreWrapper } from '~/hooks/__test__/makeStoreWrapper'

import ApiRecordPanel from './ApiRecordPanel'
import type { ObservationSearch } from './search'
import type { TApiObservationDetail, TApiRecord } from './spec'

vi.mock('~/graphql/client', () => ({ browserGraphQLRequest: vi.fn() }))
vi.mock('~/hooks/useTrans', () => ({ default: () => ({ t: (key: string) => key, locale: 'en' }) }))
vi.mock('~/stores/account/hooks', () => ({ default: () => ({ accountScope: 'test-account' }) }))
vi.mock('~/ui/Drawer', () => ({
  default: ({ children }: { children: React.ReactNode }) => <div>{children}</div>,
}))
vi.mock('~/ui/Buttons/CopyButton', () => ({
  default: () => (
    <button type='button' aria-label='copy'>
      copy
    </button>
  ),
}))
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

const requestId = `GPI_${'q'.repeat(118)}`
const request: TApiRecord = {
  recordId: requestId,
  recordType: 'REQUESTS',
  requestId,
  occurredAt: '2026-12-18T10:00:00Z',
  completedAt: '2026-12-18T10:00:00.342Z',
  status: 200,
  durationMs: 342,
  executionStatus: 'PARTIAL_FAILED',
  executionErrorCount: 2,
  executionErrorClasses: ['forbidden', 'resolver_error'],
  operationType: 'MULTI_ROOT',
  rootFieldCount: 3,
  accessComplete: true,
  stage: null,
  action: null,
  result: null,
  reason: null,
}
const decisions: TApiRecord[] = ['article.read', 'ticket.read', 'ticket.update'].map(
  (action, index) => ({
    ...request,
    recordId: String(71 + index),
    recordType: 'DECISIONS',
    status: null,
    durationMs: null,
    executionStatus: null,
    executionErrorCount: null,
    executionErrorClasses: null,
    operationType: null,
    rootFieldCount: null,
    accessComplete: null,
    stage: 'FIELD_AUTHORIZATION',
    action,
    result: index === 2 ? 'deny' : 'allow',
    reason: index === 2 ? 'permission_denied' : null,
  }),
)
const requestDetail: TApiObservationDetail = {
  record: request,
  relatedRequest: null,
  relatedDecisions: {
    total: 3,
    snapshotToken: 'snapshot',
    windowStart: '2026-12-18T00:00:00Z',
    windowEnd: '2026-12-19T00:00:00Z',
    visibleUntil: '2026-12-18T11:00:00Z',
    retainedAfter: '2026-11-18T00:00:00Z',
    endCursor: null,
    hasNextPage: false,
    entries: decisions,
  },
}
const decisionDetail: TApiObservationDetail = {
  record: decisions[2],
  relatedRequest: request,
  relatedDecisions: null,
}

function Page({ changed }: { changed: (search: ObservationSearch) => void }) {
  const [search, setSearch] = useState<ObservationSearch>({
    view: 'records',
    recordType: 'REQUESTS',
    recordId: requestId,
    status: 200,
  })
  return search.recordId ? (
    <ApiRecordPanel
      community='home'
      search={search}
      onSearch={(value) => {
        changed(value)
        setSearch(value)
      }}
    />
  ) : null
}

test('HTTP200部分失败与3条准入决定独立呈现；进入拒绝决定再返回只有同一层Drawer', async () => {
  vi.mocked(browserGraphQLRequest)
    .mockResolvedValue({ communityApiObservation: requestDetail })
    .mockResolvedValueOnce({ communityApiObservation: requestDetail })
    .mockResolvedValueOnce({ communityApiObservation: decisionDetail })
  const changed = vi.fn()
  render(<Page changed={changed} />, {
    wrapper: makeStoreWrapper({
      queryClient: new QueryClient({ defaultOptions: { queries: { retry: false } } }),
    }),
  })
  let dialog = await screen.findByRole('dialog')
  expect(await within(dialog).findByText('monitor.partialFailed')).toBeTruthy()
  expect(within(dialog).getByText('HTTP').parentElement?.querySelector('dd')?.textContent).toBe(
    '200',
  )
  expect(
    within(dialog).getByText('monitor.errors').parentElement?.querySelector('dd')?.textContent,
  ).toBe('2')
  expect(
    within(dialog).getByText('monitor.rootFields').parentElement?.querySelector('dd')?.textContent,
  ).toBe('3')
  expect(within(dialog).getByText(requestId)).toBeTruthy()
  expect(within(dialog).getAllByRole('button', { name: /monitor.allowed/ })).toHaveLength(2)
  fireEvent.click(within(dialog).getByRole('button', { name: /ticket.update.*monitor.denied/ }))
  await waitFor(() =>
    expect(changed.mock.lastCall?.[0]).toMatchObject({
      recordId: '73',
      recordType: 'REQUESTS',
      detailRecordType: 'DECISIONS',
      status: 200,
    }),
  )
  dialog = await screen.findByRole('dialog', { name: 'monitor.apiDecisions' })
  expect(await within(dialog).findByText('permission_denied')).toBeTruthy()
  expect(screen.getAllByRole('dialog')).toHaveLength(1)
  fireEvent.click(within(dialog).getByRole('button', { name: 'monitor.back' }))
  dialog = await screen.findByRole('dialog', { name: 'monitor.apiRequests' })
  expect(await within(dialog).findByText('monitor.partialFailed')).toBeTruthy()
  expect(changed.mock.lastCall?.[0]).toMatchObject({
    recordId: requestId,
    recordType: 'REQUESTS',
    recordTab: 'overview',
    recordTrail: [],
  })
  expect(screen.getAllByRole('dialog')).toHaveLength(1)
})
