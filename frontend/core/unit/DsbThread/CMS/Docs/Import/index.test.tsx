import { fireEvent, render, screen } from '@testing-library/react'
import type { ReactNode } from 'react'
import { expect, it, vi } from 'vitest'

import DocumentImport from './index'

const { useLogic } = vi.hoisted(() => ({ useLogic: vi.fn() }))
vi.mock('./useLogic', () => ({ default: useLogic }))
vi.mock('~/hooks/useTrans', () => ({ default: () => ({ t: (key: string) => key }) }))
vi.mock('~/ui/Buttons/Button', () => ({
  default: ({
    children,
    onClick,
    disabled,
  }: {
    children: ReactNode
    onClick?: () => void
    disabled?: boolean
  }) => (
    <button type='button' onClick={onClick} disabled={disabled}>
      {children}
    </button>
  ),
}))
vi.mock('./salon', () => ({ default: () => ({}) }))
vi.mock('./ArchiveStep', () => ({ default: () => null }))
vi.mock('./salon/job_targets', () => ({ default: () => ({}) }))
vi.mock('./RepoStep', () => ({ default: () => null }))
vi.mock('./JobTargets', () => ({ default: () => <div>targets</div> }))

function renderJob(job: object, retry = vi.fn()) {
  useLogic.mockReturnValue({ job, retry })
  render(
    <DocumentImport collectionId='collection' collections={[]} jobId='job' onJobChange={vi.fn()} />,
  )
}

it('shows the job status and only server-authorized actions during analysis', () => {
  renderJob({ status: 'analyzing', progress: {}, actions: ['cancel'] })
  expect(screen.getByRole('status')).toHaveTextContent('dsb.doc.bulk_import.job.analyzing')
  expect(screen.getByText('dsb.doc.bulk_import.job.cancel')).toBeInTheDocument()
  expect(screen.queryByText('dsb.doc.bulk_import.job.retry')).toBeNull()
  expect(screen.queryByText('targets')).toBeNull()
})

it('offers retry only when it is authorized and the failure is retryable', () => {
  renderJob({
    status: 'failed',
    progress: {},
    actions: ['retry'],
    retryable: true,
    retryGeneration: 'first',
  })
  expect(screen.getByText('dsb.doc.bulk_import.job.retry')).toBeInTheDocument()
  expect(screen.queryByText('dsb.doc.bulk_import.job.cancel')).toBeNull()
})

it('renders each unit’s staging counts without counting staged documents as committed', () => {
  renderJob({
    status: 'processing',
    actions: ['cancel'],
    targets: [{ targetKey: 'first', newCollectionSpec: { name: 'Desktop' } }],
    plan: {
      units: [
        { unitId: 'a', targetKeys: ['first'] },
        { unitId: 'b', targetKeys: ['cloud'] },
      ],
    },
    progress: {
      units: {
        a: { total: 3, ready: 2, pending: 1, skipped: 0, failed: 0 },
        b: { total: 1, ready: 0, pending: 0, skipped: 0, failed: 1 },
      },
    },
  })
  expect(screen.getByText(/Desktop/)).toBeInTheDocument()
  expect(screen.getByText(/ready 2 \/ 3/)).toBeInTheDocument()
  expect(screen.getByText(/failed_count 1/)).toBeInTheDocument()
})

it('uses a localized failure message without showing a server error code', () => {
  renderJob({ status: 'failed', progress: {}, actions: [], errorCode: 'import_intent_conflict' })
  expect(screen.getByRole('alert')).toHaveTextContent('dsb.doc.bulk_import.job.intentConflict')
  expect(document.body).not.toHaveTextContent('import_intent_conflict')
})

it('does not offer a retry without an authoritative failure generation', () => {
  renderJob({
    status: 'failed',
    progress: {},
    actions: ['retry'],
    retryable: true,
    retryGeneration: null,
  })
  expect(screen.queryByText('dsb.doc.bulk_import.job.retry')).toBeNull()
})

it('offers manual retry after an analysis timeout without starting it automatically', () => {
  const retry = vi.fn()
  renderJob(
    {
      status: 'failed',
      errorCode: 'import_execution_timeout',
      progress: {},
      actions: ['retry'],
      retryable: true,
      retryGeneration: 'first',
    },
    retry,
  )
  expect(screen.getByRole('alert')).toHaveTextContent('dsb.doc.bulk_import.job.executionTimeout')
  expect(document.body).not.toHaveTextContent('import_execution_timeout')
  expect(retry).not.toHaveBeenCalled()
  fireEvent.click(screen.getByRole('button', { name: 'dsb.doc.bulk_import.job.retry' }))
  expect(retry).toHaveBeenCalledOnce()
})

it('keeps both unit counts visible after a partial timeout and explains what retry preserves', () => {
  renderJob({
    status: 'failed',
    errorCode: 'import_execution_timeout',
    actions: ['retry'],
    retryable: true,
    retryGeneration: 'second',
    targets: [],
    plan: {
      units: [
        { unitId: 'a', targetKeys: ['Desktop'] },
        { unitId: 'b', targetKeys: ['Cloud'] },
      ],
    },
    progress: {
      units: {
        a: { total: 2, ready: 2, pending: 0, skipped: 0, failed: 0 },
        b: { total: 1, ready: 0, pending: 0, skipped: 0, failed: 1 },
      },
    },
  })
  expect(screen.getByRole('alert')).toHaveTextContent('dsb.doc.bulk_import.job.timeoutRetry')
  expect(screen.getByText(/Desktop/)).toBeInTheDocument()
  expect(screen.getByText(/Cloud/)).toBeInTheDocument()
  expect(screen.getByText(/ready 2 \/ 2/)).toBeInTheDocument()
  expect(screen.getByText(/failed_count 1/)).toBeInTheDocument()
})

it('does not suggest retry when the server withholds the action', () => {
  renderJob({
    status: 'failed',
    errorCode: 'import_execution_timeout',
    progress: {},
    actions: [],
    retryable: true,
    retryGeneration: 'first',
  })
  expect(screen.getByRole('alert')).not.toHaveTextContent('dsb.doc.bulk_import.job.timeoutRetry')
  expect(screen.queryByText('dsb.doc.bulk_import.job.retry')).toBeNull()
})
