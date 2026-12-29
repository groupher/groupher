import { GATE_ACTION } from '@groupher/contracts/gate'
import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import type { ReactNode } from 'react'
import { expect, it, vi } from 'vitest'

import { GraphQLRequestError } from '~/graphql/client'

import FindingRegression from './FindingRegression'
import Insights from './Insights'
import { productHref } from './product'
import {
  commitMcpFindingProductLink,
  mcpEvidence,
  mcpFeedback,
  mcpFinding,
  mcpFindings,
  mcpInsightsOverview,
  mcpTraces,
  previewMcpFindingProductLink,
  updateMcpFindingStatus,
} from './queries'
import { traceFilter, traceFromFinding, validateInsightSearch } from './search'

const { gate, request } = vi.hoisted(() => ({ gate: vi.fn(), request: vi.fn() }))

vi.mock('~/hooks/useGate', () => ({ default: gate }))
vi.mock('~/stores/account/hooks', () => ({ default: () => ({ accountScope: 'viewer' }) }))
vi.mock('~/hooks/useTrans', () => ({
  default: () => ({ locale: 'en', t: (key: string) => key }),
}))
vi.mock('~/graphql/client', async (importOriginal) => ({
  ...(await importOriginal<typeof import('~/graphql/client')>()),
  browserGraphQLRequest: request,
}))
vi.mock('~/platform/Link', () => ({
  default: ({ href, children }: { href: string; children: ReactNode }) => (
    <a href={href}>{children}</a>
  ),
}))
vi.mock('@tanstack/react-router', () => ({
  useRouter: () => ({ origin: 'https://ws.groupher.localhost' }),
  Link: ({ children, search }: { children: ReactNode; search?: object }) => (
    <a href='/mcp-insights' data-search={JSON.stringify(search)}>
      {children}
    </a>
  ),
}))

const windowFrom = '2026-12-13T11:00:00.000Z'
const windowUntil = '2026-12-14T11:00:00.000Z'
const ingestedBefore = '2026-12-14T11:01:00.000137Z'
const findingId = '32b68399-a023-49f7-aa20-b370180bc6cb'
const callId = '6eec3c57-2f65-4532-af2e-de56ff1af065'
const productLink = {
  productType: 'FEEDBACK_POST',
  communitySlug: 'home',
  targetRef: 'feedback-1',
  href: '/home/post/1',
  insertedAt: windowUntil,
}
const evidenceWindow = {
  windowStart: windowFrom,
  windowEnd: windowUntil,
  visibleUntil: ingestedBefore,
}
const finding = {
  findingId,
  snapshotToken: 'snapshot-1',
  title: 'Pages dimension rejected',
  active: true,
  status: 'OPEN',
  statusVersion: 3,
  occurrences: 15,
  ratioPpm: 150_000,
  firstSeenAt: windowFrom,
  lastSeenAt: windowUntil,
  component: 'community_analysis_pages',
  detector: 'mcp_parameter_error',
  reason: 'dimension:invalid_enum',
  computedAt: ingestedBefore,
  metrics: {
    failure_stage: 'parameter',
    failure_field: 'dimension',
    error_code: 'invalid_enum',
  },
  windowFrom,
  windowUntil,
  ingestedBefore,
}

function renderInsights(search: Parameters<typeof Insights>[0]['search'], changeSearch = vi.fn()) {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } })

  return render(
    <QueryClientProvider client={client}>
      <Insights search={search} changeSearch={changeSearch} />
    </QueryClientProvider>,
  )
}

it('opens Findings by default and applies its category to the server query', async () => {
  gate.mockReturnValue({ can: () => true, loading: false, error: null })
  request.mockClear()
  request.mockResolvedValue({ pagedMcpFindings: { entries: [], latestAnalyzedAt: windowUntil } })
  const { unmount } = renderInsights({ findingDetector: 'mcp_authorization_rate' })

  expect(await screen.findByText('mcp_insights.empty_findings')).toBeTruthy()
  expect(request).toHaveBeenCalledWith(
    mcpFindings,
    expect.objectContaining({ detector: 'mcp_authorization_rate', status: 'OPEN' }),
    { accountScope: 'viewer' },
  )
  unmount()
})

it.each([
  [null, 'not_collected'],
  [ingestedBefore, 'empty_traces'],
])(
  'labels an empty trace list with its independent collection status (%s)',
  async (latestReceivedAt, label) => {
    gate.mockReturnValue({ can: () => true, loading: false, error: null })
    request.mockClear()
    request.mockResolvedValue({ pagedMcpCalls: { entries: [], latestReceivedAt } })
    const { unmount } = renderInsights({ view: 'traces', tool: 'community_analysis_pages' })

    expect(await screen.findByText(`mcp_insights.${label}`)).toBeTruthy()
    expect(request).toHaveBeenCalledWith(
      mcpTraces,
      expect.objectContaining({
        filter: expect.objectContaining({ tool: 'community_analysis_pages' }),
      }),
      { accountScope: 'viewer' },
    )
    unmount()
  },
)

it('requires the global gate before issuing a direct trace query', () => {
  const can = vi.fn(() => false)
  gate.mockReturnValue({ can, loading: false, error: null })
  request.mockClear()

  const { unmount } = renderInsights({ view: 'traces', callId })

  expect(can).toHaveBeenCalledWith(GATE_ACTION.MCP_INSIGHTS_READ)
  expect(screen.getByText('mcp_insights.denied')).toBeTruthy()
  expect(request).not.toHaveBeenCalled()
  expect(screen.queryByText('mcp_insights.traces')).toBeNull()
  unmount()
})

it('opens actual evidence using the finding window, cutoff and evidence filters', async () => {
  gate.mockReturnValue({ can: () => true, loading: false, error: null })
  request.mockImplementation(async (document) => {
    if (document === mcpFinding) return { mcpFinding: finding }
    if (document === mcpEvidence) {
      return {
        mcpFindingEvidence: {
          ...evidenceWindow,
          entries: [
            {
              callId,
              tool: finding.component,
              occurredAt: windowFrom,
              failureStage: 'parameter',
              failureField: 'dimension',
              errorCode: 'invalid_enum',
            },
          ],
          hasNextPage: false,
          evidenceExpired: false,
          evidenceComplete: false,
          retainedAfter: windowFrom,
        },
      }
    }
    throw new Error('Unexpected query')
  })
  const { unmount } = renderInsights({ findingId, evidenceLogin: 'viewer' })

  const evidence = await screen.findByRole('link', { name: /community_analysis_pages/ })
  expect(JSON.parse(evidence.dataset.search ?? '{}')).toMatchObject({
    view: 'traces',
    callId,
    tool: 'community_analysis_pages',
    login: 'viewer',
    windowStart: windowFrom,
    windowEnd: windowUntil,
    visibleUntil: ingestedBefore,
    failureStage: 'parameter',
    failureField: 'dimension',
    errorCode: 'invalid_enum',
    result: 'rejected',
  })
  expect(await screen.findByText('monitor.evidenceIncomplete')).toBeTruthy()
  unmount()
})

it('refreshes a stale snapshot and uses the new evidence bounds for list and single call links', async () => {
  gate.mockReturnValue({ can: () => true, loading: false, error: null })
  request.mockClear()
  const stale = new GraphQLRequestError(Response.json({}), [
    { extensions: { code: 'finding_snapshot_stale' } },
  ])
  const cutoff = '2026-12-14T11:05:00.000Z'
  request
    .mockResolvedValueOnce({ mcpFinding: finding })
    .mockRejectedValueOnce(stale)
    .mockResolvedValueOnce({
      mcpFinding: {
        ...finding,
        snapshotToken: 'snapshot-2',
        ingestedBefore: cutoff,
        occurrences: 20,
      },
    })
    .mockResolvedValueOnce({
      mcpFindingEvidence: {
        ...evidenceWindow,
        windowEnd: ingestedBefore,
        visibleUntil: cutoff,
        mcpRelease: 'reopened-v2',
        entries: [{ callId, tool: finding.component, occurredAt: windowUntil }],
      },
    })
  const { unmount } = renderInsights({ findingId })
  const trace = await screen.findByRole('link', { name: /community_analysis_pages/ })
  expect(await screen.findByText('monitor.evidenceSnapshotChanged')).toBeTruthy()
  const list = screen.getByRole('link', { name: 'mcp_insights.open_traces' })
  for (const link of [trace, list]) {
    expect(JSON.parse(link.dataset.search ?? '{}')).toMatchObject({
      windowEnd: ingestedBefore,
      visibleUntil: cutoff,
      mcpRelease: 'reopened-v2',
    })
  }
  expect(
    request.mock.calls
      .filter(([doc]) => doc === mcpEvidence)
      .map(([, variables]) => variables.snapshotToken),
  ).toEqual(['snapshot-1', 'snapshot-2'])
  fireEvent.click(screen.getByRole('button', { name: 'mcp_insights.preview', expanded: false }))
  const note = screen.getByText(/Pages dimension rejected/, { selector: 'pre' })
  expect(note.textContent).toContain(cutoff)
  expect(note.textContent).toContain(callId)
  unmount()
})

it('resets invalid pagination and stops after one unsuccessful snapshot recovery', async () => {
  gate.mockReturnValue({ can: () => true, loading: false, error: null })
  request.mockClear()
  let revision = 0
  request.mockImplementation(async (document) => {
    if (document === mcpFinding) {
      revision += 1
      return { mcpFinding: { ...finding, snapshotToken: String(revision) } }
    }
    throw new GraphQLRequestError(Response.json({}), [
      { extensions: { code: 'invalid_finding_cursor' } },
    ])
  })
  const change = vi.fn()
  const { unmount } = renderInsights({ findingId, evidenceCursor: 'expired' }, change)
  await waitFor(() => expect(request).toHaveBeenCalledTimes(4))
  await screen.findByRole('alert')
  expect(change).toHaveBeenCalledExactlyOnceWith({ evidenceCursor: undefined }, true)
  expect(revision).toBe(2)
  fireEvent.click(screen.getByRole('button', { name: 'mcp_insights.retry' }))
  await waitFor(() => expect(request).toHaveBeenCalledTimes(6))
  expect(revision).toBe(3)
  expect(screen.queryByText('mcp_insights.open_traces')).toBeNull()
  expect(screen.queryByText('mcp_insights.regression')).toBeNull()
  unmount()
})

it('normalizes URL filters and preserves the explicit missing-field predicate', () => {
  const trace = traceFromFinding(
    { ...finding, metrics: { failure_stage: 'parameter', failure_field: null } },
    { evidenceRequestId: 'rq_1' },
    callId,
  )
  expect(traceFilter(validateInsightSearch(trace))).toMatchObject({
    missingFailureField: true,
    windowStart: windowFrom,
    visibleUntil: ingestedBefore,
    requestId: 'rq_1',
  })
  expect(validateInsightSearch({ callId: '17', windowStart: '2026-12-14' })).toMatchObject({
    callId: undefined,
    windowStart: undefined,
  })
  expect(
    validateInsightSearch({ findingDetector: 'command_pending' }).findingDetector,
  ).toBeUndefined()
})

it('keeps the overview cutoff on the exact result drill-down', async () => {
  gate.mockReturnValue({ can: () => true, loading: false, error: null })
  request.mockClear()
  request.mockResolvedValue({
    mcpInsightsOverview: {
      total: 100,
      succeeded: 80,
      rejected: 15,
      failed: 0,
      unavailable: 0,
      unknown: 5,
      distinctUsers: 4,
      distinctCommunities: 2,
      p95DurationMs: 26,
      tools: [],
      windowStart: windowFrom,
      windowEnd: windowUntil,
      visibleUntil: ingestedBefore,
    },
  })

  const { unmount } = renderInsights({
    view: 'overview',
    tool: finding.component,
    client: 'client-demo',
  })
  const rejected = await screen.findByRole('link', { name: '15' })

  expect(JSON.parse(rejected.dataset.search ?? '{}')).toMatchObject({
    view: 'traces',
    result: 'rejected',
    tool: finding.component,
    client: 'client-demo',
    windowStart: windowFrom,
    windowEnd: windowUntil,
    visibleUntil: ingestedBefore,
  })
  expect(request).toHaveBeenCalledWith(mcpInsightsOverview, expect.any(Object), {
    accountScope: 'viewer',
  })
  unmount()
})

it('shows the tool manifest and links feedback to its one public call', async () => {
  gate.mockReturnValue({ can: () => true, loading: false, error: null })
  request.mockClear()
  const tools = renderInsights({ view: 'tools' })
  expect(screen.getAllByText('community_analysis_pages').length).toBeGreaterThan(0)
  expect(request).not.toHaveBeenCalled()
  tools.unmount()

  request.mockResolvedValue({
    pagedMcpFeedback: {
      eligibleCalls: 5,
      feedbackCalls: 1,
      entries: [
        {
          callId,
          tool: finding.component,
          category: 'missing_capability',
          occurredAt: windowUntil,
        },
      ],
      windowStart: windowFrom,
      windowEnd: windowUntil,
      visibleUntil: ingestedBefore,
    },
  })
  const feedback = renderInsights({
    view: 'feedback',
    feedbackCategory: 'missing_capability',
    login: 'viewer',
    result: 'failed',
  })
  const evidence = await screen.findByRole('link', { name: /community_analysis_pages/ })
  expect(screen.getByText(/20%.*1 \/ 5/)).toBeTruthy()
  expect(JSON.parse(evidence.dataset.search ?? '{}')).toMatchObject({
    view: 'traces',
    callId,
    tool: finding.component,
    visibleUntil: ingestedBefore,
  })
  expect(JSON.parse(evidence.dataset.search ?? '{}')).not.toHaveProperty('result')
  const feedbackQuery = request.mock.calls.find(([document]) => document === mcpFeedback)
  expect(feedbackQuery?.[1]).toMatchObject({ category: 'missing_capability' })
  expect(feedbackQuery?.[1].filter).not.toHaveProperty('result')
  feedback.unmount()
})

it('lets platform readers open a finding without revealing write controls', async () => {
  gate.mockReturnValue({
    can: (action: string) => action === GATE_ACTION.MCP_INSIGHTS_READ,
    loading: false,
    error: null,
  })
  request.mockImplementation(async (document) =>
    document === mcpFinding
      ? { mcpFinding: { ...finding, productLinks: [productLink] } }
      : { mcpFindingEvidence: { entries: [] } },
  )

  const { unmount } = renderInsights({ findingId })
  expect(await screen.findByText(finding.title)).toBeTruthy()
  expect(screen.getByText('mcp_insights.versions')).toBeTruthy()
  expect(screen.queryByRole('button', { name: 'mcp_insights.update_status' })).toBeNull()
  expect(screen.queryByText('mcp_insights.product_link')).toBeNull()
  expect(screen.getByRole('link', { name: /feedback-1/ }).getAttribute('href')).toBe(
    'https://groupher.localhost/home/post/1',
  )
  unmount()
})

it('opens recurrence evidence in its exact release and allows explicit reopen after review', async () => {
  gate.mockReturnValue({ can: () => true, loading: false, error: null })
  request.mockClear()
  request.mockImplementation(async (document) => {
    if (document === mcpFinding)
      return {
        mcpFinding: {
          ...finding,
          status: 'RESOLVED',
          recurrenceAt: windowUntil,
          recurrenceFrom: windowUntil,
          recurrenceUntil: ingestedBefore,
          recurrenceIngestedBefore: ingestedBefore,
          recurrenceRelease: 'v3',
        },
      }
    if (document === mcpEvidence)
      return {
        mcpFindingEvidence: {
          windowStart: windowUntil,
          windowEnd: ingestedBefore,
          visibleUntil: ingestedBefore,
          mcpRelease: 'v3',
          entries: [{ callId, tool: finding.component, occurredAt: windowUntil }],
          evidenceExpired: false,
        },
      }
    if (document === updateMcpFindingStatus)
      return { updateMcpFindingStatus: { findingId, status: 'OPEN', statusVersion: 4 } }
    throw new Error('Unexpected request')
  })

  const { unmount } = renderInsights({ findingId, reviewEvidence: true })
  const trace = await screen.findByRole('link', { name: /community_analysis_pages/ })
  expect(JSON.parse(trace.dataset.search ?? '{}')).toMatchObject({
    callId,
    mcpRelease: 'v3',
    windowStart: windowUntil,
    windowEnd: ingestedBefore,
    visibleUntil: ingestedBefore,
  })
  expect(request).toHaveBeenCalledWith(mcpEvidence, expect.objectContaining({ review: true }), {
    accountScope: 'viewer',
  })
  fireEvent.click(screen.getByRole('button', { name: 'mcp_insights.reopen' }))
  await waitFor(() =>
    expect(request).toHaveBeenCalledWith(
      updateMcpFindingStatus,
      {
        findingId,
        expectedVersion: 3,
        status: 'OPEN',
        release: 'v3',
      },
      { accountScope: 'viewer' },
    ),
  )
  unmount()
})

it('opens supplemental history without applying the original snapshot window to the Trace', async () => {
  gate.mockReturnValue({ can: () => true, loading: false, error: null })
  request.mockClear()
  request.mockImplementation(async (document) =>
    document === mcpFinding
      ? { mcpFinding: { ...finding, status: 'RESOLVED' } }
      : {
          mcpFindingEvidence: {
            ...evidenceWindow,
            windowEnd: ingestedBefore,
            entries: [{ callId, tool: finding.component, occurredAt: windowUntil }],
            evidenceExpired: false,
          },
        },
  )

  const { unmount } = renderInsights({ findingId, historyEvidence: true })
  const trace = await screen.findByRole('link', { name: /community_analysis_pages/ })
  const target = JSON.parse(trace.dataset.search ?? '{}')
  expect(target).toMatchObject({ callId })
  expect(target).toMatchObject({ windowEnd: ingestedBefore, visibleUntil: ingestedBefore })
  expect(screen.queryByText('mcp_insights.open_traces')).toBeNull()
  expect(screen.queryByText('mcp_insights.regression')).toBeNull()
  expect(request).toHaveBeenCalledWith(mcpEvidence, expect.objectContaining({ history: true }), {
    accountScope: 'viewer',
  })
  unmount()
})

it('keeps identity and client payloads out of the regression note', () => {
  const sample = {
    callId,
    tool: finding.component,
    failureStage: 'parameter',
    failureField: 'dimension',
    errorCode: 'invalid_enum',
    mcpRelease: 'v3',
    login: 'private-login',
    communitySlug: 'private-community',
    client: 'private-client',
    summary: { received: 'private-input' },
  }
  const { unmount } = render(<FindingRegression finding={finding} entries={[sample]} />)
  fireEvent.click(screen.getByRole('button', { name: 'mcp_insights.preview' }))
  const note = screen.getByText(/Pages dimension rejected/).textContent ?? ''

  expect(note).toContain(callId)
  expect(note).toContain('dimension')
  expect(note).toContain('v3')
  expect(note).not.toContain('private-')
  unmount()
})

it('submits status with the current version and retries product submission with the same command', async () => {
  gate.mockReturnValue({ can: () => true, loading: false, error: null })
  request.mockClear()
  let commitAttempts = 0
  request.mockImplementation(async (document) => {
    if (document === mcpFinding)
      return { mcpFinding: { ...finding, productLinks: commitAttempts > 1 ? [productLink] : [] } }
    if (document === mcpEvidence) return { mcpFindingEvidence: { entries: [] } }
    if (document === updateMcpFindingStatus)
      return { updateMcpFindingStatus: { findingId, status: 'RESOLVED', statusVersion: 4 } }
    if (document === previewMcpFindingProductLink)
      return {
        previewMcpFindingProductLink: {
          title: 'Approved preview',
          body: 'Safe summary',
          previewToken: 'preview-signature',
        },
      }
    if (document === commitMcpFindingProductLink) {
      commitAttempts += 1
      if (commitAttempts === 1) throw new Error('Timed out after submitting')
      return { commitMcpFindingProductLink: { targetRef: 'feedback-1', href: '/home/post/1' } }
    }
    throw new Error('Unexpected request')
  })

  const { unmount } = renderInsights({ findingId })
  await screen.findByText(finding.title)
  fireEvent.change(screen.getByLabelText('mcp_insights.status', { exact: true }), {
    target: { value: 'RESOLVED' },
  })
  fireEvent.change(screen.getByLabelText('mcp_insights.disposition_release'), {
    target: { value: 'v2' },
  })
  fireEvent.click(screen.getByRole('button', { name: 'mcp_insights.update_status' }))
  await waitFor(() =>
    expect(request).toHaveBeenCalledWith(
      updateMcpFindingStatus,
      {
        findingId,
        status: 'RESOLVED',
        expectedVersion: 3,
        release: 'v2',
      },
      { accountScope: 'viewer' },
    ),
  )

  const panel = within(screen.getByRole('region', { name: 'mcp_insights.product_link' }))
  fireEvent.change(panel.getByLabelText('mcp_insights.community'), { target: { value: 'home' } })
  fireEvent.click(panel.getByRole('button', { name: 'mcp_insights.preview' }))
  await screen.findByText('Approved preview')
  fireEvent.click(screen.getByRole('button', { name: 'mcp_insights.submit_link' }))
  await screen.findByText('mcp_insights.link_error')
  fireEvent.click(screen.getByRole('button', { name: 'mcp_insights.submit_link' }))
  const link = await screen.findByRole('link', { name: 'mcp_insights.open_link' })
  expect(link.getAttribute('href')).toBe('https://groupher.localhost/home/post/1')
  expect((await screen.findByRole('link', { name: /feedback-1/ })).getAttribute('href')).toBe(
    'https://groupher.localhost/home/post/1',
  )
  const commits = request.mock.calls.filter(
    ([document]) => document === commitMcpFindingProductLink,
  )
  expect(commits).toHaveLength(2)
  expect(commits[0][1].commandId).toMatch(/^[a-f0-9-]{36}$/)
  expect(commits[0][1].previewToken).toBe('preview-signature')
  expect(commits[0][1]).toEqual(commits[1][1])
  unmount()
})

it('routes Roadmap to Workspace and public products to the same environment Community', () => {
  const source = 'https://ws.groupher-preview-01.localhost'
  expect(productHref('/home/kanban/ticket/123', 'ROADMAP', source)).toBe('/home/kanban/ticket/123')
  expect(productHref('/home/changelog/6', 'CHANGELOG', source)).toBe(
    'https://groupher-preview-01.localhost/home/changelog/6',
  )
  expect(productHref('//other.example/home/post/1', 'FEEDBACK_POST', source)).toBeUndefined()
})

it('sends a relative window and drops both cursors when overview filters change', async () => {
  gate.mockReturnValue({ loading: false, can: () => true })
  request.mockResolvedValue({})
  const change = vi.fn()
  const { container, unmount } = renderInsights(
    {
      view: 'overview',
      traceCursor: 'old-trace',
      feedbackCursor: 'old-feedback',
      ...evidenceWindow,
    },
    change,
  )

  const form = container.querySelector('form')!
  fireEvent.change(within(form).getByLabelText('mcp_insights.window'), { target: { value: '7' } })
  fireEvent.submit(form)

  expect(change.mock.calls[0][0]).toMatchObject({
    windowDays: 7,
    windowStart: undefined,
    windowEnd: undefined,
    visibleUntil: undefined,
    traceCursor: undefined,
    feedbackCursor: undefined,
  })
  unmount()
})

it('rejects an unauthorized explicit source without falling back to an allowed MCP view', () => {
  gate.mockReturnValue({
    can: (action: string) => action === GATE_ACTION.MCP_INSIGHTS_READ,
    loading: false,
  })
  request.mockClear()
  const { unmount } = renderInsights({ view: 'api' })
  expect(screen.getByText('monitor.sourceDenied')).toBeTruthy()
  expect(request).not.toHaveBeenCalled()
  expect(screen.queryByText('mcp_insights.empty_findings')).toBeNull()
  unmount()
})
