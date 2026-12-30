import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { act, renderHook, waitFor } from '@testing-library/react'
import { createElement, type ReactNode } from 'react'
import { afterEach, expect, it, vi } from 'vitest'

import { GraphQLRequestError } from '~/graphql/client'

import useLogic from './useLogic'

const { request } = vi.hoisted(() => ({ request: vi.fn() }))
vi.mock('./schema', () => ({
  default: {
    job: 'job',
    start: 'start',
    retry: 'retry',
    cancel: 'cancel',
    selectTargets: 'select',
    confirm: 'confirm',
  },
}))
vi.mock('~/graphql/client', async () => ({
  ...(await vi.importActual('~/graphql/client')),
  browserGraphQLRequest: request,
}))
vi.mock('~/hooks/useTrans', () => ({ default: () => ({ t: (key: string) => key }) }))
vi.mock('~/stores/account/hooks', () => ({ default: () => ({ accountScope: 'user:alice' }) }))
vi.mock('~/stores/community/hooks', () => ({ default: () => ({ slug: 'home' }) }))
vi.mock('~/query/mutation/optimistic/execute', () => ({
  createCommandHandle: () => ({ commandId: crypto.randomUUID() }),
  executeCommand: ({
    request,
    variables,
    commandId,
  }: {
    request: (input: object) => unknown
    variables: object
    commandId: string
  }) => request({ ...variables, commandId }),
}))

const job = {
  jobId: 'job-id',
  status: 'reviewing',
  planRevision: 0,
  expiresAt: '2026-12-29T12:00:00Z',
  progress: {},
  targets: [],
  plan: null,
  sourceCollections: [{ sourceCollectionKey: 'docs', title: 'Docs', slug: 'docs' }],
  retryable: false,
  actions: ['cancel', 'selectTargets'],
}

function mount(jobId?: string) {
  const client = new QueryClient()
  const navigate = vi.fn(async () => {})
  const view = renderHook(() => useLogic(jobId, navigate), {
    wrapper: ({ children }: { children: ReactNode }) =>
      createElement(QueryClientProvider, { client }, children),
  })
  return { ...view, navigate }
}

afterEach(() => sessionStorage.clear())

it('starts a community job and reuses the command after losing its response', async () => {
  request.mockRejectedValueOnce(new Error('lost')).mockResolvedValueOnce({ startDocImport: job })
  const { result, navigate } = mount()
  act(() => result.current.setRepoUrl('https://github.com/acme/docs'))
  act(() => result.current.analyze())
  await waitFor(() => expect(result.current.error).toBeTruthy())
  act(() => result.current.analyze())
  await waitFor(() => expect(navigate).toHaveBeenCalledWith(job.jobId))
  const variables = request.mock.calls[0]![1]
  expect(variables).toEqual({
    community: 'home',
    source: { platform: 'github', repo: 'acme/docs', branch: 'main', contentRoot: '.' },
    commandId: expect.any(String),
  })
  expect(request.mock.calls[1]![1]).toEqual(variables)
})

it('recovers by job id, submits explicit targets and only cancels on request', async () => {
  const targets = [
    { targetKey: 'guide', existingCollectionId: 'collection', sourceCollectionKeys: ['docs'] },
  ]
  request
    .mockResolvedValueOnce({ importJob: job })
    .mockResolvedValueOnce({ selectDocImportTargets: { ...job, targets, planRevision: 1 } })
    .mockResolvedValueOnce({ cancelDocImport: { ...job, status: 'cancelled', actions: [] } })
  const { result, unmount } = mount(job.jobId)
  await waitFor(() => expect(result.current.job).toEqual(job))
  expect(request).toHaveBeenCalledWith(
    'job',
    { community: 'home', jobId: job.jobId },
    expect.objectContaining({ accountScope: 'user:alice' }),
  )
  act(() => result.current.selectTargets(targets, []))
  await waitFor(() => expect(result.current.job?.planRevision).toBe(1))
  expect(request.mock.calls[1]![1]).toEqual({
    community: 'home',
    jobId: job.jobId,
    planRevision: 0,
    targets,
    decisions: [],
  })
  act(() => result.current.cancel())
  await waitFor(() => expect(result.current.job?.status).toBe('cancelled'))
  unmount()
  expect(request.mock.calls.map(([operation]) => operation)).toEqual(['job', 'select', 'cancel'])
})

it('retries an eligible job with a new command identity', async () => {
  request
    .mockResolvedValueOnce({
      importJob: {
        ...job,
        status: 'failed',
        retryable: true,
        retryGeneration: 'first',
        actions: ['retry'],
      },
    })
    .mockResolvedValueOnce({ retryDocImport: { ...job, status: 'analyzing' } })
  const { result } = mount(job.jobId)
  await waitFor(() => expect(result.current.job?.retryable).toBe(true))
  act(() => result.current.retry())
  await waitFor(() => expect(result.current.job?.status).toBe('analyzing'))
  expect(request.mock.calls[1]![1]).toEqual({
    community: 'home',
    jobId: job.jobId,
    retryGeneration: 'first',
    commandId: expect.any(String),
  })
})

it('hides the previous projection after a failed permission recheck', async () => {
  request.mockResolvedValueOnce({ importJob: job }).mockRejectedValueOnce(new Error('forbidden'))
  const { result } = mount(job.jobId)
  await waitFor(() => expect(result.current.job).toEqual(job))
  act(() => result.current.refresh())
  await waitFor(() => expect(result.current.error).toBeTruthy())
  expect(result.current.job).toBeUndefined()
})

it('confirms only saved decisions and replays the same command after a lost response', async () => {
  const decisions = [{ targetKey: 'guide', contentKey: 'intro', action: 'useSource' }]
  const reviewing = {
    ...job,
    planRevision: 2,
    actions: ['selectTargets'],
    plan: {
      decisions,
      operations: [],
      conflicts: [],
      units: [{ unitId: 'unit-1', targetKeys: ['guide'] }],
    },
  }
  request
    .mockResolvedValueOnce({ importJob: reviewing })
    .mockRejectedValueOnce(new Error('lost'))
    .mockResolvedValueOnce({ importJob: reviewing })
    .mockResolvedValueOnce({
      confirmDocImport: { ...reviewing, status: 'processing', actions: [] },
    })
  const { result } = mount(job.jobId)
  await waitFor(() => expect(result.current.job?.planRevision).toBe(2))
  act(() => result.current.confirm())
  await waitFor(() => expect(result.current.error).toBeTruthy())
  await waitFor(() => expect(request).toHaveBeenCalledTimes(3))
  act(() => result.current.confirm())
  await waitFor(() => expect(result.current.job?.status).toBe('processing'))
  const inputs = request.mock.calls.filter(([name]) => name === 'confirm').map(([, input]) => input)
  expect(inputs[0]).toEqual({
    community: 'home',
    jobId: job.jobId,
    planRevision: 2,
    decisions,
    commandId: expect.any(String),
  })
  expect(inputs[1]).toEqual(inputs[0])
})

it('does not confirm a plan with unresolved conflicts', async () => {
  request.mockResolvedValueOnce({
    importJob: {
      ...job,
      planRevision: 1,
      actions: ['confirm'],
      plan: { units: [], operations: [], decisions: [], conflicts: [{ code: 'missingBase' }] },
    },
  })
  const { result } = mount(job.jobId)
  await waitFor(() => expect(result.current.job?.planRevision).toBe(1))
  act(() => result.current.confirm())
  expect(request).toHaveBeenCalledTimes(1)
})

it('reuses a lost retry only for the same plan and failure generation', async () => {
  const failed = {
    ...job,
    status: 'failed',
    retryable: true,
    actions: ['retry'],
    retryGeneration: 'first',
  }
  request
    .mockResolvedValueOnce({ importJob: failed })
    .mockRejectedValueOnce(new Error('lost'))
    .mockResolvedValueOnce({ importJob: failed })
    .mockRejectedValueOnce(new Error('lost'))
    .mockResolvedValueOnce({ importJob: { ...failed, retryGeneration: 'second' } })
    .mockResolvedValueOnce({ retryDocImport: { ...job, status: 'analyzing' } })
  const { result } = mount(job.jobId)
  await waitFor(() => expect(result.current.job?.retryable).toBe(true))
  act(() => result.current.retry())
  await waitFor(() => expect(request).toHaveBeenCalledTimes(3))
  await waitFor(() => expect(result.current.busy).toBe(false))
  act(() => result.current.retry())
  await waitFor(() => expect(result.current.job?.retryGeneration).toBe('second'))
  act(() => result.current.retry())
  await waitFor(() => expect(result.current.job?.status).toBe('analyzing'))
  const retries = request.mock.calls.filter(([operation]) => operation === 'retry')
  expect(retries.map(([, variables]) => variables.retryGeneration)).toEqual([
    'first',
    'first',
    'second',
  ])
  const commands = request.mock.calls
    .filter(([operation]) => operation === 'retry')
    .map(([, variables]) => variables.commandId)
  expect(commands).toHaveLength(3)
  expect(commands[0]).toBe(commands[1])
  expect(commands[1]).not.toBe(commands[2])
})

it.each([
  ['import_intent_conflict', 'stale'],
  ['import_forbidden', 'forbidden'],
  ['unknown', 'failed'],
])('shows a safe message for %s without exposing target details', async (reasonCode, key) => {
  request
    .mockResolvedValueOnce({ importJob: job })
    .mockRejectedValueOnce(
      new GraphQLRequestError(new Response(), [
        { message: 'private target', extensions: { reasonCode } },
      ]),
    )
  const { result } = mount(job.jobId)
  await waitFor(() => expect(result.current.job).toEqual(job))
  act(() => result.current.selectTargets([], []))
  await waitFor(() => expect(result.current.error).toBe(`dsb.doc.bulk_import.job.${key}`))
})

it('sends the original generation on the first retry from a stale tab', async () => {
  const failed = {
    ...job,
    status: 'failed',
    retryable: true,
    actions: ['retry'],
    retryGeneration: 'first',
  }
  const next = { ...failed, retryGeneration: 'second' }
  request
    .mockResolvedValueOnce({ importJob: failed })
    .mockResolvedValueOnce({ importJob: next })
    .mockResolvedValueOnce({ retryDocImport: { ...job, status: 'analyzing' } })
    .mockRejectedValueOnce(
      new GraphQLRequestError(new Response(), [
        { message: 'conflict', extensions: { reasonCode: 'import_intent_conflict' } },
      ]),
    )
    .mockResolvedValueOnce({ importJob: { ...job, status: 'analyzing' } })
  const stale = mount(job.jobId)
  await waitFor(() => expect(stale.result.current.job?.retryGeneration).toBe('first'))
  const fresh = mount(job.jobId)
  await waitFor(() => expect(fresh.result.current.job?.retryGeneration).toBe('second'))
  act(() => fresh.result.current.retry())
  await waitFor(() => expect(fresh.result.current.job?.status).toBe('analyzing'))
  act(() => stale.result.current.retry())
  await waitFor(() => expect(stale.result.current.job?.status).toBe('analyzing'))
  const retries = request.mock.calls.filter(([operation]) => operation === 'retry')
  expect(retries.map(([, variables]) => variables.retryGeneration)).toEqual(['second', 'first'])
  expect(retries[0][1].commandId).not.toBe(retries[1][1].commandId)
})
