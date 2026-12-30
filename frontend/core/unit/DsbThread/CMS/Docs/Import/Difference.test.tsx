import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { fireEvent, render, screen, waitFor } from '@testing-library/react'
import { expect, it, vi } from 'vitest'

import Difference from './Difference'

const request = vi.hoisted(() => vi.fn())
vi.mock('./schema', () => ({ default: { difference: 'difference' } }))
vi.mock('~/graphql/client', () => ({ browserGraphQLRequest: request }))
vi.mock('~/hooks/useTrans', () => ({ default: () => ({ t: (key: string) => key }) }))
vi.mock('~/stores/community/hooks', () => ({ default: () => ({ slug: 'home' }) }))
vi.mock('~/stores/account/hooks', () => ({ default: () => ({ accountScope: 'alice' }) }))

const row = {
  targetKey: 'guide',
  sourceCollectionKey: 'docs',
  nodeKey: 'intro',
  contentKey: 'body',
  operation: 'conflict',
  decision: null,
  contentDecision: null,
  navigationDecision: null,
}
const review = {
  jobId: 'job',
  planRevision: 2,
  expiresAt: new Date(Date.now() + 60_000).toISOString(),
}
const side = { status: 'absent', truncated: false, value: null }
const part = { base: side, source: side, local: side }

function mount(expiresAt = review.expiresAt) {
  render(
    <QueryClientProvider client={new QueryClient()}>
      <Difference review={{ ...review, expiresAt }} row={row} />
    </QueryClientProvider>,
  )
  const summary = screen.getByText('dsb.doc.bulk_import.job.difference')
  expect(request).not.toHaveBeenCalled()
  fireEvent.click(summary)
  return summary
}

it('loads one operation on demand and marks truncation and unavailable history', async () => {
  request.mockResolvedValueOnce({
    docImportDifference: {
      articleTitle: {
        base: { ...side, status: 'available', value: 'A' },
        source: { ...side, status: 'available', value: 'B' },
        local: { ...side, status: 'available', value: 'C' },
      },
      body: { ...part, source: { status: 'available', truncated: true, value: '<b>text</b>' } },
      navigation: { ...part, base: { ...side, status: 'unavailable' } },
      assets: { ...part, base: { ...side, status: 'expired' } },
    },
  })
  const summary = mount()
  expect(await screen.findByText('<b>text</b>')).toBeInTheDocument()
  const title = screen.getByText('dsb.doc.bulk_import.job.articleTitle').closest('section')
  expect(title?.querySelectorAll('pre')).toHaveLength(3)
  expect(Array.from(title!.querySelectorAll('pre'), (node) => node.textContent)).toEqual([
    'A',
    'B',
    'C',
  ])
  expect(
    screen.getByText('dsb.doc.bulk_import.job.navigation').closest('section'),
  ).not.toContainElement(screen.getByText('A'))
  expect(screen.getByText('dsb.doc.bulk_import.job.truncated')).toBeInTheDocument()
  expect(screen.getByText('dsb.doc.bulk_import.job.unavailable')).toBeInTheDocument()
  expect(screen.getByText('dsb.doc.bulk_import.job.expired')).toBeInTheDocument()
  expect(request.mock.calls[0][1]).toEqual({
    community: 'home',
    jobId: 'job',
    planRevision: 2,
    targetKey: 'guide',
    sourceCollectionKey: 'docs',
    nodeKey: 'intro',
    contentKey: 'body',
  })
  fireEvent.click(summary)
  await waitFor(() => expect(screen.queryByText('<b>text</b>')).toBeNull())
})

it('hides details on authorization failure', async () => {
  request.mockRejectedValueOnce(new Error('forbidden'))
  mount()
  expect(await screen.findByRole('alert')).toHaveTextContent(
    'dsb.doc.bulk_import.job.differenceFailed',
  )
})

it('does not request details for an expired plan', async () => {
  mount('2000-01-01T00:00:00Z')
  expect(await screen.findByRole('alert')).toHaveTextContent(
    'dsb.doc.bulk_import.job.differenceFailed',
  )
  expect(request).not.toHaveBeenCalled()
})
