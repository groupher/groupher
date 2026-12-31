import { SERVICE_DEFINITIONS } from '../services.ts'
import type { Projection, Query, Ref } from './types.ts'

const registry = new Map(SERVICE_DEFINITIONS.map((service) => [service.id, service]))
const states = new Set([
  'running',
  'stopped',
  'starting',
  'stopping',
  'external',
  'error',
  'unavailable',
])

function record(value: unknown): Record<string, unknown> {
  return value && typeof value === 'object' && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : {}
}

function metric(value: unknown, fields: string[], now: number, windowMs: number) {
  const sample = record(value)
  const { at } = sample
  if (typeof at !== 'number' || !Number.isSafeInteger(at) || at > now || at < now - windowMs)
    return null
  const result: Record<string, number> = { at }
  for (const field of fields) {
    const number = sample[field]
    if (typeof number === 'number' && Number.isFinite(number) && number >= 0) result[field] = number
  }
  return Object.keys(result).length > 1 ? result : null
}

/** 从已核验的服务快照提取异常列表或单个登记服务的就绪状态、依赖和窗口内最新指标。 */
export function status(services: unknown, q: Query, ref: Ref): Projection {
  const snapshot = record(services)
  const rows = new Map<string, string>()
  if (!Array.isArray(snapshot.services)) return { summary: {}, error: 'no_data' }
  for (const value of snapshot.services) {
    const row = record(value)
    if (typeof row.id !== 'string' || !registry.has(row.id)) continue
    if (rows.has(row.id)) return { summary: {}, error: 'no_data' }
    rows.set(
      row.id,
      typeof row.status === 'string' && states.has(row.status) ? row.status : 'unknown',
    )
  }
  if (!rows.size) return { summary: {}, error: 'no_data' }

  const describe = (id: string) => {
    const state = rows.get(id) ?? 'unknown'
    const ready = state === 'external' || state === 'unknown' ? null : state === 'running'
    return { serviceId: id, ref: ref('service', id), status: state, ready }
  }
  const exceptions = [...rows.keys()].map(describe).filter((row) => !row.ready)
  const summary = {
    total: rows.size,
    healthy: rows.size - exceptions.length,
    abnormal: exceptions.length,
  }
  if (q.serviceId === undefined) return { summary, items: exceptions }

  const id = q.serviceId
  const definition = registry.get(id)
  if (!definition || !rows.has(id)) return { summary, error: 'no_data' }
  const policy = definition.startPolicy
  const dependencies = (ids: string[] | undefined, required: boolean) =>
    (ids ?? []).filter((key) => registry.has(key)).map((key) => ({ ...describe(key), required }))
  const now = Date.now()
  const windowMs = Math.min(q.windowMs ?? 60_000, 3_600_000)
  const metrics = record(record(snapshot.metrics)[id])
  const samples = metrics.serviceId === id ? metrics : {}
  return {
    summary: {
      ...summary,
      ...describe(id),
      windowMs,
      server: metric(samples.server, ['cpuPercent', 'rssBytes', 'processCount'], now, windowMs),
      browser: metric(samples.browser, ['heapBytes', 'busyPercent'], now, windowMs),
    },
    items: [
      ...dependencies(policy?.requiredDependencies, true),
      ...dependencies(policy?.optionalDependencies, false),
    ],
  }
}
