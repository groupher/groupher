import { expect, it, vi } from 'vitest'

import { dispatchImport } from './http'

const jobId = 'd4ad6ae9-7c8c-43e6-8962-c9e6cb0ab79c'
const analysis = { jobId, phase: 'analyze', attempt: 1 }
const unit = { jobId, phase: 'apply', attempt: 2, planRevision: 3, unitId: jobId }
const binding = () => ({
  create: vi.fn(),
  get: vi.fn().mockResolvedValue({ status: async () => ({ status: 'unknown' }) }),
})
const request = (body: string) =>
  new Request('https://import.test/internal/import/dispatch', {
    method: 'POST',
    body,
  })

it('dispatches each phase only through its bound Workflow with the original coordinates', async () => {
  const ANALYSIS_WORKFLOW = binding()
  const APPLY_WORKFLOW = binding()
  const env = { ANALYSIS_WORKFLOW, APPLY_WORKFLOW }
  for (const [key, target, id] of [
    [analysis, ANALYSIS_WORKFLOW, `import-${jobId}-analyze-1`],
    [unit, APPLY_WORKFLOW, `import-${jobId}-apply-2-3-${jobId}`],
  ] as const) {
    const response = await dispatchImport(request(JSON.stringify(key)), env)
    expect(response.status).toBe(200)
    expect(await response.json()).toEqual({ instanceId: id })
    expect(target.create).toHaveBeenCalledExactlyOnceWith({ id, params: key })
  }
})

it('rejects malformed requests and extra credentials before creating an instance', async () => {
  const env = { ANALYSIS_WORKFLOW: binding(), APPLY_WORKFLOW: binding() }
  for (const input of ['{', JSON.stringify({ ...analysis, source: 'untrusted' })]) {
    const response = await dispatchImport(request(input), env)
    expect(response.status).toBe(400)
    expect(await response.json()).toEqual({ errorCode: 'import_input_invalid', retryable: false })
  }
  expect(env.ANALYSIS_WORKFLOW.create).not.toHaveBeenCalled()
  expect(env.APPLY_WORKFLOW.create).not.toHaveBeenCalled()
})

it('reports an unconfirmed create as retryable without exposing the provider error', async () => {
  const env = { ANALYSIS_WORKFLOW: binding(), APPLY_WORKFLOW: binding() }
  env.ANALYSIS_WORKFLOW.create.mockRejectedValue(new Error('provider details'))
  const response = await dispatchImport(request(JSON.stringify(analysis)), env)
  expect(response.status).toBe(503)
  expect(await response.json()).toEqual({
    errorCode: 'import_dispatch_unavailable',
    retryable: true,
  })
})

it.each(['errored', 'terminated'])(
  'reconciles a %s instance without reporting dispatch success',
  async (status) => {
    const env = { ANALYSIS_WORKFLOW: binding(), APPLY_WORKFLOW: binding() }
    const instanceId = 'import-' + jobId + '-analyze-1'
    env.ANALYSIS_WORKFLOW.get.mockResolvedValue({
      status: async () => ({ status, error: 'private' }),
    })
    const result = await dispatchImport(request(JSON.stringify(analysis)), env)
    expect(result.status).toBe(409)
    expect(await result.json()).toEqual({
      instanceId,
      status,
      errorCode: 'import_workflow_failed',
      retryable: false,
    })
    const queried = await dispatchImport(request(JSON.stringify(analysis)), env, 'status')
    expect(await queried.json()).toEqual({ instanceId, status })
    expect(env.ANALYSIS_WORKFLOW.create).not.toHaveBeenCalled()
  },
)

it('surfaces a terminal instance after a lost create response', async () => {
  const env = { ANALYSIS_WORKFLOW: binding(), APPLY_WORKFLOW: binding() }
  env.ANALYSIS_WORKFLOW.create.mockRejectedValue(new Error('lost'))
  env.ANALYSIS_WORKFLOW.get
    .mockResolvedValueOnce({ status: async () => ({ status: 'unknown' }) })
    .mockResolvedValueOnce({ status: async () => ({ status: 'errored' }) })
  const response = await dispatchImport(request(JSON.stringify(analysis)), env)
  expect(response.status).toBe(409)
  expect((await response.json()).status).toBe('errored')
  expect(env.ANALYSIS_WORKFLOW.create).toHaveBeenCalledOnce()
})

it.each(['unknown', 'complete', 'running'])('queries %s without creating work', async (status) => {
  const env = { ANALYSIS_WORKFLOW: binding(), APPLY_WORKFLOW: binding() }
  env.APPLY_WORKFLOW.get.mockResolvedValue({ status: async () => ({ status, output: 'private' }) })
  const result = await dispatchImport(request(JSON.stringify(unit)), env, 'status')
  expect(result.status).toBe(200)
  expect(await result.json()).toEqual({
    instanceId: 'import-' + jobId + '-apply-2-3-' + jobId,
    status,
  })
  expect(env.APPLY_WORKFLOW.create).not.toHaveBeenCalled()
})

it('does not launch work when a status lookup is exhausted', async () => {
  const env = { ANALYSIS_WORKFLOW: binding(), APPLY_WORKFLOW: binding() }
  env.ANALYSIS_WORKFLOW.get.mockRejectedValue(new Error('provider unavailable'))
  const result = await dispatchImport(request(JSON.stringify(analysis)), env, 'status')
  expect(result.status).toBe(503)
  expect(await result.json()).toEqual({ errorCode: 'import_dispatch_unavailable', retryable: true })
  expect(env.ANALYSIS_WORKFLOW.create).not.toHaveBeenCalled()
})
