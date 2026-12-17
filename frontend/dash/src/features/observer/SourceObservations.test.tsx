import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { useState } from 'react'
import { expect, test, vi } from 'vitest'

import { GraphQLRequestError } from '~/graphql/client'
import validateFindingsSearch from '~/unit/DsbThread/Logger/Findings/validateSearch'

import { type ObservationSearch, validateObservationSearch } from './search'
import SourceObservations from './SourceObservations'
import type { ObservationSource } from './sources'

vi.mock('~/hooks/useTrans', () => ({
  default: () => ({ t: (key: string) => key, locale: 'en' }),
}))
vi.mock('~/stores/account/hooks', () => ({ default: () => ({ accountScope: 'test-account' }) }))

const findingId = '44137709-018e-4ae7-8dcb-6251a90d17ac'
const eventId = '678645c9-59f0-436b-9d2e-dbaf187cf14b'
const anchor = '2026-12-17T10:00:00.000Z'
const finding = {
  findingId,
  title: 'Ticket sync failed',
  reason: 'projection_failed',
  category: 'TICKET_SYNC',
  severity: 'WARNING',
  impact: { count: 1, unit: 'TICKETS', unknown: false },
  snapshotToken: 'snapshot',
  firstSeenAt: anchor,
  lastSeenAt: anchor,
} as const

function source(): ObservationSource {
  return {
    key: ['global', 'logs'],
    recordsLabel: 'logger.events',
    recordIdLabel: 'observer.eventId',
    finding: vi.fn().mockResolvedValue(finding),
    findings: vi.fn().mockResolvedValue({
      entries: [{ ...finding, period: 'TODAY' }],
      groups: [
        { period: 'TODAY', count: 4 },
        { period: 'PAST_WEEK', count: 18 },
      ],
      hasNextPage: true,
      endCursor: 'next',
    }),
    evidence: vi.fn().mockResolvedValue({
      entries: [
        {
          eventId,
          occurredAt: anchor,
          event: 'Projection failed',
          component: 'ticket_projection',
          outcome: 'failed',
          level: 'error',
          errorCode: 'failed',
          httpRequestId: 'request-1',
        },
      ],
      evidenceExpired: false,
      hasNextPage: true,
      endCursor: 'evidence-next',
    }),
    records: vi.fn(),
    record: vi.fn(),
  }
}

test('直达发现及证据页使用 URL 中的 ID 和游标，默认展示概览', async () => {
  const implementation = source()
  const onSearch = vi.fn()
  const search = validateObservationSearch({
    anchor,
    findingId,
    cursor: 'page-two',
    evidenceCursor: 'evidence-two',
  })
  render(
    <QueryClientProvider client={new QueryClient()}>
      <SourceObservations source={implementation} search={search} onSearch={onSearch} />
    </QueryClientProvider>,
  )

  expect(await screen.findByText('Ticket sync failed')).toBeTruthy()
  expect(implementation.finding).toHaveBeenCalledWith(findingId, { accountScope: 'test-account' })
  const summary = await screen.findByText(/Projection failed ·/)
  fireEvent.click(summary)
  summary.parentElement?.setAttribute('open', '')
  const panel = within(summary.parentElement!)
  expect(panel.getByText('observer.overview')).toBeTruthy()
  const raw = panel.getByText('observer.raw')
  expect(raw.parentElement?.hasAttribute('open')).toBe(false)
  expect(implementation.evidence).toHaveBeenCalledWith(
    findingId,
    'snapshot',
    { accountScope: 'test-account' },
    'evidence-two',
  )
  fireEvent.click(screen.getByText('logger.findingBack'))
  expect(onSearch).toHaveBeenCalledWith(
    expect.objectContaining({ cursor: 'page-two', findingId: undefined, anchor }),
  )
})

test('只展示当前页有记录的分组，翻页通过 URL 保留固定窗口', async () => {
  const onSearch = vi.fn()
  render(
    <QueryClientProvider client={new QueryClient()}>
      <SourceObservations source={source()} onSearch={onSearch} search={{ anchor }} />
    </QueryClientProvider>,
  )
  expect(await screen.findByText('Ticket sync failed')).toBeTruthy()
  expect(screen.getByText(/observer.today/).textContent).toContain('4')
  expect(screen.queryByText(/observer.pastWeek/)).toBeNull()
  fireEvent.click(screen.getByText('logger.next'))
  expect(onSearch).toHaveBeenCalledWith(expect.objectContaining({ anchor, cursor: 'next' }))
})

test.each([
  { code: 'invalid_finding_cursor', recovers: true },
  { code: 'finding_snapshot_stale', recovers: false },
])('过期证据链接最多自动恢复一次 ($code)', async ({ code, recovers }) => {
  const implementation = source()
  vi.mocked(implementation.finding)
    .mockResolvedValueOnce(finding)
    .mockResolvedValue({
      ...finding,
      snapshotToken: 'latest',
    })
  const error = new GraphQLRequestError(new Response(), [{ message: code, extensions: { code } }])
  const evidence = vi.mocked(implementation.evidence).mockRejectedValueOnce(error)
  if (!recovers) evidence.mockRejectedValue(error)
  const onSearch = vi.fn()

  function Page() {
    const [search, setSearch] = useState<ObservationSearch>({
      anchor,
      findingId,
      cursor: 'list-two',
      evidenceCursor: 'old-cursor',
    })
    return (
      <SourceObservations
        source={implementation}
        search={search}
        onSearch={(next, replace) => {
          onSearch(next, replace)
          setSearch(next)
        }}
      />
    )
  }

  render(
    <QueryClientProvider client={new QueryClient()}>
      <Page />
    </QueryClientProvider>,
  )

  if (recovers) {
    expect(await screen.findByText(/Projection failed ·/)).toBeTruthy()
  } else {
    await waitFor(() => expect(evidence).toHaveBeenCalledTimes(2))
    expect(await screen.findByRole('button', { name: 'logger.queryError' })).toBeTruthy()
  }

  expect(onSearch).toHaveBeenCalledExactlyOnceWith(
    { anchor, findingId, cursor: 'list-two', evidenceCursor: undefined },
    true,
  )
  expect(implementation.finding).toHaveBeenCalledTimes(2)
  expect(evidence.mock.calls).toEqual([
    [findingId, 'snapshot', { accountScope: 'test-account' }, 'old-cursor'],
    [findingId, 'latest', { accountScope: 'test-account' }, undefined],
  ])
})

test.each(['findings', 'events', 'mcp', 'api'])('社区 Logs URL 保留视图 %s', (view) => {
  expect(validateFindingsSearch({ view }).view).toBe(view)
})
