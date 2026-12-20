import { QueryClient } from '@tanstack/react-query'
import { fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { useState } from 'react'
import { afterAll, beforeAll, beforeEach, expect, test, vi } from 'vitest'

import { browserGraphQLRequest, GraphQLRequestError } from '~/graphql/client'
import { makeStoreWrapper } from '~/hooks/__test__/makeStoreWrapper'

import { type ObservationSearch, validateObservationSearch } from './search'
import SourceObservations from './SourceObservations'
import { communityMcpSource, platformLogSource, type ObservationSource } from './sources'

vi.mock('~/graphql/client', async (original) => ({
  ...(await original<typeof import('~/graphql/client')>()),
  browserGraphQLRequest: vi.fn(),
}))

const clock = vi.hoisted(() => ({ now: Date.parse('2026-12-17T10:00:00.000Z'), day: '2026-12-17' }))
vi.mock('./useMonitorClock', () => ({ default: () => clock }))
beforeEach(() => {
  clock.now = Date.parse('2026-12-17T10:00:00.000Z')
  clock.day = '2026-12-17'
})

vi.mock('~/hooks/useTrans', () => ({ default: () => ({ t: (key: string) => key, locale: 'en' }) }))
vi.mock('~/stores/account/hooks', () => ({ default: () => ({ accountScope: 'test-account' }) }))
vi.mock('~/ui/Buttons/CopyButton', () => ({
  default: () => (
    <button type='button' aria-label='copy'>
      copy
    </button>
  ),
}))
vi.mock('~/ui/Drawer', () => ({
  default: ({ children }: { children: React.ReactNode }) => <div>{children}</div>,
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

const findingId = '44137709-018e-4ae7-8dcb-6251a90d17ac'
const eventId = '678645c9-59f0-436b-9d2e-dbaf187cf14b'
const anchor = '2026-12-17T10:00:00.000Z'
const finding = {
  source: 'logs',
  component: 'ticket_projection',
  detector: 'ticket_projection_failure',
  occurrences: 1,
  ratioPpm: 1,
  metrics: {},
  period: 'TODAY',
  findingId,
  title: 'Ticket sync failed',
  reason: 'projection_failed',
  category: 'TICKET_SYNC',
  severity: 'WARNING',
  impact: { count: 1, unit: 'TICKETS', unknown: false },
  snapshotToken: 'snapshot',
  firstSeenAt: anchor,
  lastSeenAt: anchor,
  createdAt: anchor,
  computedAt: anchor,
  windowFrom: anchor,
  windowUntil: anchor,
  ingestedBefore: anchor,
  active: true,
  status: 'OPEN',
  evaluationStatus: 'HIT',
  sampleCount: 1,
  lastConfirmedAt: anchor,
} as const
const record = {
  eventId,
  communityId: null,
  occurredAt: anchor,
  event: 'ticket_projection.failed',
  component: 'ticket_projection',
  outcome: 'failed',
  level: 'error',
  errorCode: 'failed',
  requestId: 'request-1',
} as const

function source(): ObservationSource {
  return {
    key: ['global', 'logs'],
    renderFilters: () => null,
    recordsLabel: 'logger.events',
    recordIdLabel: 'monitor.eventId',
    recordIdentity: platformLogSource.recordIdentity,
    recordTitle: platformLogSource.recordTitle,
    renderRecord: platformLogSource.renderRecord,
    evidenceIdentity: platformLogSource.recordIdentity,
    evidenceTitle: platformLogSource.recordTitle,
    groups: vi.fn().mockResolvedValue({
      total: 25,
      groups: [
        { period: 'TODAY', count: 4 },
        { period: 'EARLIER', count: 18 },
        { period: 'UNKNOWN', count: 3 },
      ],
    }),
    finding: vi.fn().mockResolvedValue(finding),
    findings: vi.fn().mockResolvedValue({
      total: 25,
      entries: [{ ...finding, period: 'TODAY' }],
      groups: [
        { period: 'TODAY', count: 4 },
        { period: 'PAST_WEEK', count: 18 },
      ],
      hasNextPage: true,
      endCursor: 'next',
    }),
    evidence: vi.fn().mockResolvedValue({
      entries: [record],
      evidenceExpired: false,
      hasNextPage: true,
      endCursor: 'evidence-next',
    }),
    records: vi
      .fn()
      .mockResolvedValue({ entries: [record], groups: [], hasNextPage: false, endCursor: null }),
    record: vi.fn().mockResolvedValue({ ...record, relatedEvents: [], inputs: [] }),
  }
}

function Page({
  implementation,
  initial,
  onSearch = vi.fn(),
}: {
  implementation: ObservationSource
  initial: ObservationSearch
  onSearch?: (value: ObservationSearch, replace?: boolean) => void
}) {
  const [search, setSearch] = useState(initial)
  return (
    <SourceObservations
      source={implementation}
      search={search}
      onSearch={(value, replace) => {
        onSearch(value, replace)
        setSearch(value)
      }}
    />
  )
}

function show(
  implementation: ObservationSource,
  initial: ObservationSearch,
  onSearch?: (value: ObservationSearch, replace?: boolean) => void,
) {
  render(<Page implementation={implementation} initial={initial} onSearch={onSearch} />, {
    wrapper: makeStoreWrapper({
      queryClient: new QueryClient({ defaultOptions: { queries: { retry: false } } }),
    }),
  })
}

test('直达Finding→证据→完整记录保持单Drawer，面板返回后保留证据和列表游标', async () => {
  const implementation = source()
  const onSearch = vi.fn()
  show(
    implementation,
    { anchor, findingId, cursor: 'page-two', evidenceCursor: 'evidence-two' },
    onSearch,
  )
  let dialog = await screen.findByRole('dialog')
  const evidence = await within(dialog).findByRole('button', { name: /ticket_projection.failed/ })
  fireEvent.click(evidence)
  await waitFor(() =>
    expect(implementation.record).toHaveBeenCalledWith(eventId, expect.any(Object), {
      accountScope: 'test-account',
    }),
  )
  dialog = await screen.findByRole('dialog')
  expect(screen.getAllByRole('dialog')).toHaveLength(1)
  expect(await within(dialog).findByText('monitor.ticketProjectionFailed')).toBeTruthy()
  fireEvent.click(within(dialog).getByRole('button', { name: 'monitor.back' }))
  dialog = await screen.findByRole('dialog')
  expect(await within(dialog).findByText('logger.findingEvidence')).toBeTruthy()
  expect(onSearch.mock.lastCall?.[0]).toMatchObject({
    cursor: 'page-two',
    evidenceCursor: 'evidence-two',
    findingId,
    recordId: undefined,
  })
  fireEvent.click(within(dialog).getByRole('button', { name: 'monitor.close' }))
  expect(onSearch.mock.lastCall?.[0]).toMatchObject({
    cursor: 'page-two',
    findingId: undefined,
    recordId: undefined,
  })
})

test('直接Record链接加载完整记录，Raw默认不显示，Escape关闭保留记录列表窗口', async () => {
  const implementation = source()
  const onSearch = vi.fn()
  show(implementation, { anchor, view: 'records', recordId: eventId, cursor: 'page-two' }, onSearch)
  const dialog = await screen.findByRole('dialog')
  expect(await within(dialog).findByText('monitor.ticketProjectionFailed')).toBeTruthy()
  expect(dialog.querySelector('pre')).toBeNull()
  fireEvent.click(within(dialog).getByRole('button', { name: 'monitor.raw' }))
  expect(dialog.querySelector('pre')?.textContent).toContain(eventId)
  fireEvent.keyDown(dialog, { key: 'Escape' })
  expect(onSearch.mock.lastCall?.[0]).toMatchObject({
    anchor,
    view: 'records',
    cursor: 'page-two',
    recordId: undefined,
  })
})

test('路由校验保留独立Finding ID与证据游标', () => {
  expect(
    validateObservationSearch({
      anchor,
      findingId,
      cursor: 'page-two',
      evidenceCursor: 'evidence-two',
    }),
  ).toMatchObject({ anchor, findingId, cursor: 'page-two', evidenceCursor: 'evidence-two' })
})

test.each([
  { code: 'invalid_finding_cursor', recovers: true },
  { code: 'finding_snapshot_stale', recovers: false },
])('过期证据只自动恢复一次 ($code)', async ({ code, recovers }) => {
  const implementation = source()
  const onSearch = vi.fn()
  vi.mocked(implementation.finding)
    .mockResolvedValueOnce(finding)
    .mockResolvedValue({ ...finding, snapshotToken: 'latest' })
  const error = new GraphQLRequestError(new Response(), [{ message: code, extensions: { code } }])
  const evidence = vi.mocked(implementation.evidence).mockRejectedValueOnce(error)
  if (!recovers) evidence.mockRejectedValue(error)
  show(
    implementation,
    { anchor, findingId, cursor: 'list-two', evidenceCursor: 'old-cursor' },
    onSearch,
  )
  if (recovers)
    expect(await screen.findByRole('button', { name: /ticket_projection.failed/ })).toBeTruthy()
  else {
    await waitFor(() => expect(evidence).toHaveBeenCalledTimes(2))
    expect(await screen.findByRole('button', { name: /monitor.queryError/ })).toBeTruthy()
  }
  expect(onSearch).toHaveBeenCalledExactlyOnceWith(
    expect.objectContaining({ anchor, findingId, cursor: 'list-two', evidenceCursor: undefined }),
    true,
  )
  expect(implementation.finding).toHaveBeenCalledTimes(2)
  expect(evidence.mock.calls).toEqual([
    [findingId, 'snapshot', { accountScope: 'test-account' }, 'old-cursor'],
    [findingId, 'latest', { accountScope: 'test-account' }, undefined],
  ])
})

test('EARLIER和UNKNOWN组即使初始页无成员也可直接请求，组计数不按当前页重算', async () => {
  const implementation = source()
  show(implementation, { anchor })
  const earlier = await screen.findByRole('button', { name: /monitor.earlier/ })
  expect(earlier.textContent).toContain('18')
  fireEvent.click(earlier)
  await waitFor(() =>
    expect(implementation.findings).toHaveBeenLastCalledWith(
      expect.objectContaining({ period: 'EARLIER' }),
      { accountScope: 'test-account' },
      undefined,
    ),
  )
  fireEvent.click(screen.getByRole('button', { name: /monitor.unknownCreatedAt/ }))
  await waitFor(() =>
    expect(implementation.findings).toHaveBeenLastCalledWith(
      expect.objectContaining({ period: 'UNKNOWN' }),
      { accountScope: 'test-account' },
      undefined,
    ),
  )
  expect(implementation.groups).toHaveBeenCalledTimes(1)
})

test.each(['empty', 'loading', 'error'] as const)(
  '所选Earlier被全量groups省略时仍展示该组，只有成功空页显示0 (%s)',
  async (state) => {
    const implementation = source()
    vi.mocked(implementation.groups).mockResolvedValue({
      total: 1,
      groups: [{ period: 'UNKNOWN', count: 1 }],
    })
    if (state === 'empty')
      vi.mocked(implementation.findings).mockResolvedValue({
        total: 0,
        groups: [],
        entries: [],
        hasNextPage: false,
        endCursor: null,
      })
    else if (state === 'loading')
      vi.mocked(implementation.findings).mockImplementation(() => new Promise(() => {}))
    else vi.mocked(implementation.findings).mockRejectedValue(new Error('offline'))
    show(implementation, { anchor, period: 'EARLIER' })
    expect(
      await screen.findByRole('button', {
        name: state === 'empty' ? /monitor.earlier.*0/ : /monitor.earlier.*—/,
      }),
    ).toBeTruthy()
    if (state === 'empty') {
      expect(await screen.findByText('monitor.emptyFindings')).toBeTruthy()
      const heading = screen.getByRole('button', { name: /monitor.earlier.*0/ })
      fireEvent.click(heading)
      expect(heading.getAttribute('aria-expanded')).toBe('false')
      expect(screen.queryByText('monitor.emptyFindings')).toBeNull()
      fireEvent.click(heading)
      expect(heading.getAttribute('aria-expanded')).toBe('true')
      expect(screen.getByText('monitor.emptyFindings')).toBeTruthy()
    }
    if (state === 'error')
      expect(await screen.findByRole('button', { name: /monitor.queryError/ })).toBeTruthy()
  },
)

test('历史MCP样例未过期也明确提示证据成员不完整', async () => {
  const implementation = source()
  vi.mocked(implementation.evidence).mockResolvedValue({
    entries: [record],
    evidenceExpired: false,
    evidenceComplete: false,
    hasNextPage: false,
    endCursor: null,
  } as never)
  show(implementation, { anchor, findingId })
  const dialog = await screen.findByRole('dialog')
  expect(await within(dialog).findByText('monitor.evidenceIncomplete')).toBeTruthy()
  expect(within(dialog).queryByText('logger.findingEvidenceExpired')).toBeNull()
})

test.each(['2026-12-17', '2026-12-16'])(
  '社区 MCP 日期 %s 使用稳定且不晚于可见锚点的结束时间',
  async (day) => {
    vi.mocked(browserGraphQLRequest).mockResolvedValue({ pagedCommunityMcpCalls: null } as never)
    const implementation = communityMcpSource('home')
    await implementation.records(
      { anchor, periods: { tomorrow: '', today: '', yesterday: '', week: '', month: '' }, day },
      { accountScope: 'account' },
      'next-page',
    )
    const [, variables] = vi.mocked(browserGraphQLRequest).mock.lastCall!
    const end = new Date(`${day}T00:00:00`)
    end.setDate(end.getDate() + 1)
    expect(variables).toMatchObject({
      after: 'next-page',
      filter: {
        visibleUntil: anchor,
        windowEnd: new Date(Math.min(end.getTime(), Date.parse(anchor))).toISOString(),
      },
    })
  },
)

test('成功换用新证据快照后提示，同时保留 Finding 和列表上下文', async () => {
  const implementation = source()
  vi.mocked(implementation.finding)
    .mockResolvedValueOnce(finding)
    .mockResolvedValue({ ...finding, snapshotToken: 'snapshot-new' })
  vi.mocked(implementation.evidence)
    .mockRejectedValueOnce(
      new GraphQLRequestError(new Response(), [{ extensions: { code: 'finding_snapshot_stale' } }]),
    )
    .mockResolvedValue({
      entries: [record],
      evidenceExpired: false,
      hasNextPage: false,
      endCursor: null,
    })
  show(implementation, { anchor, findingId, cursor: 'list-page', evidenceCursor: 'old-evidence' })
  expect(await screen.findByText('monitor.evidenceSnapshotChanged')).toBeTruthy()
  expect(implementation.evidence).toHaveBeenLastCalledWith(
    findingId,
    'snapshot-new',
    expect.anything(),
    undefined,
  )
})
