import { fireEvent, render, screen, waitFor } from '@testing-library/react'
import { expect, it, vi } from 'vitest'

import QueueReview from './QueueReview'

const mocks = vi.hoisted(() => ({
  request: vi.fn(),
  execute: vi.fn(),
  denied: false,
  queue: {
    revision: 7,
    approvalPolicyRevision: 2,
    approvalRequired: true,
    approvalStatus: 'PENDING',
  },
}))
vi.mock('~/stores/account/hooks', () => ({ default: () => ({ accountScope: 'reviewer' }) }))
vi.mock('~/hooks/useTrans', () => ({ default: () => ({ t: (key: string) => key }) }))
vi.mock('~/query', () => ({ graphqlQueryOptions: () => ({}) }))
vi.mock('@tanstack/react-query', () => ({
  useQuery: () => ({
    isError: mocks.denied,
    data: { docsPublishQueue: mocks.queue },
    refetch: vi.fn(),
  }),
}))
vi.mock('~/unit/DsbThread/schema/docs', () => ({ default: {} }))
vi.mock('../../Editor/collection', () => ({ default: () => 'cloud' }))
vi.mock('~/graphql/client', () => ({ browserGraphQLRequest: mocks.request }))
vi.mock('~/query/mutation/optimistic/execute', () => ({ executeCommand: mocks.execute }))
vi.mock('./schema', () => ({ preview: 'preview', diff: 'diff', approve: 'approve' }))
vi.mock('./salon', () => ({ default: () => ({}) }))
vi.mock('./PreviewPane', () => ({ default: () => 'preview' }))
vi.mock('./DiffPane', () => ({ default: () => 'difference' }))

it('restricts reviewers to preview and approval of the matching queue revision', async () => {
  const versions = { queue_revision: 7, approval_policy_revision: 2, public_release_id: 8 }
  mocks.request
    .mockResolvedValueOnce({ docsQueuePreview: { versions, page: null } })
    .mockResolvedValueOnce({ docsApprovalDiff: { versions: { queue_revision: 6 }, members: [] } })
    .mockResolvedValue({ docsApprovalDiff: { versions, members: [] } })
  render(<QueueReview community='home' />)
  await screen.findByText('preview')
  fireEvent.click(screen.getByText('dsb.doc.publication.diff'))
  await screen.findByRole('alert')
  expect(mocks.request).toHaveBeenLastCalledWith(
    'diff',
    expect.objectContaining({ versions: JSON.stringify(versions) }),
  )
  expect(screen.queryByText('dsb.doc.publication.approve')).toBeNull()
  fireEvent.click(screen.getByText('dsb.doc.publication.refresh'))
  await screen.findByText('difference')
  expect(screen.getAllByRole('button')).toHaveLength(4)
  fireEvent.click(screen.getByText('dsb.doc.publication.approve'))
  await waitFor(() =>
    expect(mocks.execute).toHaveBeenCalledWith(
      expect.objectContaining({
        variables: { community: 'home', collectionId: 'cloud', queueRevision: 7 },
      }),
    ),
  )
})

it('hides cached queue data and approval after the full queue read is denied', async () => {
  mocks.denied = true
  mocks.request.mockResolvedValue({
    docsQueuePreview: { versions: { queue_revision: 7, approval_policy_revision: 2 }, page: null },
  })
  render(<QueueReview community='home' />)
  await screen.findByRole('alert')
  expect(screen.queryByText('preview')).toBeNull()
  expect(screen.queryByText('dsb.doc.publication.approve')).toBeNull()
})
