export type ObservationSearch = {
  view?: 'findings' | 'records'
  cursor?: string
  findingId?: string
  evidenceCursor?: string
  recordId?: string
  requestId?: string
  anchor?: string
}

const text = (value: unknown, limit: number) =>
  typeof value === 'string' && value.trim().length <= limit ? value.trim() || undefined : undefined

const uuid = (value: unknown) => {
  const candidate = text(value, 36)
  return candidate && /^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/i.test(candidate)
    ? candidate.toLowerCase()
    : undefined
}

/** 读取来源浏览器的路由状态，并限制游标、标识和固定时间窗。 */
export function validateObservationSearch(input: unknown): ObservationSearch | undefined {
  if (!input || typeof input !== 'object' || Array.isArray(input)) return undefined
  const row = input as Record<string, unknown>
  const anchor = text(row.anchor, 32)
  const timestamp = anchor ? Date.parse(anchor) : NaN

  return {
    view: row.view === 'records' ? 'records' : 'findings',
    cursor: text(row.cursor, 2048),
    findingId: uuid(row.findingId),
    evidenceCursor: text(row.evidenceCursor, 2048),
    recordId: uuid(row.recordId),
    requestId: text(row.requestId, 128),
    anchor:
      Number.isFinite(timestamp) && timestamp > 0 ? new Date(timestamp).toISOString() : undefined,
  }
}
