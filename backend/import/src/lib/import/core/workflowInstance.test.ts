import { expect, it, vi } from 'vitest'

import { decodeDispatch, startWorkflow, workflowInstanceId } from './workflowInstance'

const jobId = 'd4ad6ae9-7c8c-43e6-8962-c9e6cb0ab79c'
const unitId = '66ec742f-1b70-420c-8dbd-3085ead45d23'
const analysis = { jobId, phase: 'analyze', attempt: 1 } as const
const unit = { jobId, phase: 'apply', attempt: 1, planRevision: 2, unitId } as const

it('uses the exact event identity for each phase', () => {
  expect(workflowInstanceId(analysis)).toBe(`import-${jobId}-analyze-1`)
  expect(workflowInstanceId(unit)).toBe(`import-${jobId}-apply-1-2-${unitId}`)
  const keys = [
    analysis,
    unit,
    { ...analysis, jobId: unitId },
    { ...analysis, attempt: 2 },
    { ...unit, attempt: 2 },
    { ...unit, planRevision: 3 },
    { ...unit, unitId: jobId },
  ]
  expect(new Set(keys.map(workflowInstanceId)).size).toBe(keys.length)
})

it('rejects extra fields, invalid keys and missing unit coordinates', () => {
  expect(decodeDispatch(analysis)).toEqual(analysis)
  expect(decodeDispatch(unit)).toEqual(unit)
  for (const input of [
    null,
    [],
    { ...analysis, jobId: '../job' },
    { ...analysis, attempt: 0 },
    { ...analysis, attempt: 1.5 },
    { ...analysis, unitId: '' },
    { ...analysis, source: {} },
    { ...analysis, phase: 'apply' },
    { ...unit, planRevision: 0 },
    { ...unit, unitId: '' },
  ])
    expect(decodeDispatch(input)).toBeNull()
})

it.each([analysis, unit])(
  'recovers $phase after a lost response and duplicate delivery',
  async (key) => {
    const instances = new Map<string, { id: string; status: () => Promise<{ status: string }> }>()
    const binding = {
      create: vi.fn(async ({ id }: { id: string }) => {
        if (instances.has(id)) throw new Error('duplicate')
        instances.set(id, { id, status: async () => ({ status: 'running' }) })
        throw new Error('lost response')
      }),
      get: vi.fn(async (id: string) => instances.get(id)!),
    }
    const id = await startWorkflow(binding, key)
    expect(await startWorkflow(binding, key)).toBe(id)
    expect(instances.size).toBe(1)
    expect(binding.get).toHaveBeenCalledWith(id)
    expect(binding.create).toHaveBeenCalledExactlyOnceWith({ id, params: key })
  },
)

it.each(['unknown', 'missing', 'unavailable'])(
  'preserves the create error when lookup is %s',
  async (state) => {
    const error = new Error('create failed')
    const binding = {
      create: vi.fn().mockRejectedValue(error),
      get: vi.fn(async (id: string) => {
        if (state === 'missing') throw new Error('missing')
        return {
          id,
          status: async () => {
            if (state === 'unavailable') throw new Error('unavailable')
            return { status: 'unknown' }
          },
        }
      }),
    }
    await expect(startWorkflow(binding, analysis)).rejects.toBe(error)
  },
)

it('concurrent deliveries converge on the winning instance', async () => {
  const instances = new Set<string>()
  const binding = {
    create: vi.fn(async ({ id }: { id: string }) => {
      if (instances.has(id)) throw new Error('already exists')
      instances.add(id)
      return { id, status: async () => ({ status: 'queued' }) }
    }),
    get: vi.fn(async (id: string) => ({
      id,
      status: async () => ({ status: instances.has(id) ? 'running' : 'unknown' }),
    })),
  }
  const id = workflowInstanceId(analysis)
  expect(
    await Promise.all([startWorkflow(binding, analysis), startWorkflow(binding, analysis)]),
  ).toEqual([id, id])
  expect([...instances]).toEqual([id])
})
