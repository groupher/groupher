import { expect, it, vi } from 'vitest'

import { GroupherGraphQLError, requestGroupherGraphQL } from './lib/groupherGraphql'

const mocks = vi.hoisted(() => ({
  apply: vi.fn(),
  fail: vi.fn(),
  prepare: vi.fn(),
  stage: vi.fn(),
}))

vi.mock('cloudflare:workers', () => ({ WorkflowEntrypoint: class {} }))
vi.mock('../workers/importWorkflow', () => ({ ImportWorkflow: class {} }))
vi.mock('./app', () => ({ createApp: vi.fn() }))
vi.mock('./lib/import/core/preview-store/cloudflare', () => ({ createR2PreviewStore: vi.fn() }))
vi.mock('./lib/import/threads/docs/publisher', () => ({
  prepareDocStaging: mocks.prepare,
  stagePreviewDoc: mocks.stage,
}))
vi.mock('./lib/import/transport/phoenix/docsImport', () => ({
  applyDocImport: mocks.apply,
  failDocImport: mocks.fail,
}))

const payload = {
  community: 'home',
  jobRef: 'job-1',
  sourceRefs: ['docs/a.md'],
  previewRef: 'prv_1',
  attemptRef: 'attempt-1',
}

const parseError = async (code: number, reasonCode?: string) => {
  try {
    await requestGroupherGraphQL(
      'mutation { applyDocImport { id } }',
      {},
      {
        graphqlEndpoint: 'https://example.test/graphql',
        fetchImpl: async () =>
          Response.json({
            errors: [{ message: 'Import request rejected', extensions: { code, reasonCode } }],
          }),
      },
    )
  } catch (error) {
    if (error instanceof GroupherGraphQLError) return error
    throw error
  }
  throw new Error('Expected the GraphQL client to reject the response')
}

const run = async (error: GroupherGraphQLError) => {
  // Load the Worker at test runtime so the Node type-check doesn't import Cloudflare globals.
  const workerEntrypoint = '../cf-worker'
  const { ApplyWorkflow } = await import(workerEntrypoint)
  mocks.prepare.mockResolvedValue({ markdownSource: null, titleSources: [] })
  mocks.stage.mockResolvedValue('ready')
  mocks.apply.mockRejectedValue(error)
  mocks.fail.mockResolvedValue(undefined)
  return Reflect.apply(ApplyWorkflow.prototype.run, { env: { ARTIFACTS: {} } }, [
    { payload },
    { do: (_name: string, action: () => unknown) => action() },
  ]) as Promise<void>
}

it('records a numeric-only GraphQL rejection as workflow failure and rethrows it', async () => {
  const error = await parseError(4587)
  expect(error.code).toBeUndefined()
  await expect(run(error)).rejects.toBe(error)
  expect(mocks.fail).toHaveBeenCalledExactlyOnceWith(
    'home',
    'job-1',
    'doc_import_workflow_failed',
    error.message,
    { serviceSubject: 'service:import' },
  )
})

it.each([
  [4579, 'target_revision_conflict'],
  [4580, 'import_intent_conflict'],
] as const)('records %s as %s without rethrowing the conflict', async (code, reasonCode) => {
  const error = await parseError(code, reasonCode)
  await expect(run(error)).resolves.toBeUndefined()
  expect(mocks.fail).toHaveBeenCalledExactlyOnceWith('home', 'job-1', reasonCode, error.message, {
    serviceSubject: 'service:import',
  })
})
