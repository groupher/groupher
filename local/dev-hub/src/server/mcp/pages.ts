import { createHash, createHmac, randomBytes } from 'node:crypto'

import type { Projection, Ref } from './types.ts'

type Fields = Record<string, unknown>
type Position = {
  scope: string
  mark: string
  offset: number
  issued: number
  type: 'page' | 'after'
}
const size = (value: unknown) =>
  Buffer.byteLength(
    JSON.stringify({ content: [{ type: 'text', text: JSON.stringify(value) }] }),
    'utf8',
  )
/** 仅用于会话内比较同一查询的归属与水位。 */
export const hash = (value: unknown) =>
  createHash('sha256').update(JSON.stringify(value)).digest('hex')

/** 每个 stdio 连接独占引用和游标空间，客户端只持有随机标识。 */
export class Pages {
  private secret = randomBytes(32)
  private cursors = new Map<string, Position>()
  constructor(private now = Date.now) {}
  refs(scope: string): Ref {
    return (type, key) =>
      createHmac('sha256', this.secret)
        .update(JSON.stringify([scope, type, key]))
        .digest('base64url')
        .slice(0, 24)
  }
  private remember(token: string, value: Position) {
    if (this.cursors.size >= 512) this.cursors.delete(this.cursors.keys().next().value!)
    this.cursors.set(token, value)
  }
  position(token: string, scope: string, type: Position['type']) {
    const entry = this.cursors.get(token)
    if (!entry || entry.scope !== scope || entry.type !== type) return null
    return { ...entry, expired: this.now() - entry.issued > 300000 }
  }
  render(
    base: Fields,
    projection: Projection,
    scope: string,
    mark: string,
    offset: number,
    limit: number,
    watch: boolean,
    diagnostic: boolean,
  ) {
    const budget = diagnostic ? 8192 : 2048
    const next = randomBytes(18).toString('base64url')
    const cursor = watch ? randomBytes(18).toString('base64url') : undefined
    const rows = projection.items ?? []
    const out: Fields = {
      ...projection.summary,
      ...base,
      truncated: false,
      ...(cursor ? { cursor } : {}),
    }
    const items: Fields[] = []
    const fits = () => size({ ...out, items, next, truncated: false }) <= budget
    // 先预留一条记录，避免摘要占满页面后悄悄跳过可展示的条目。
    if (rows[offset]) items.push(rows[offset])
    if (!fits()) {
      for (const k of Object.keys(projection.summary).reverse()) {
        if (
          Object.hasOwn(base, k) ||
          ['failures', 'gaps', 'blocked', 'firstFailure', 'total'].includes(k)
        )
          continue
        delete out[k]
        out.truncated = true
        if (fits()) break
      }
    }
    items.length = 0
    let index = offset
    for (; index < rows.length && items.length < limit; index++) {
      items.push(rows[index])
      if (fits()) continue
      items.pop()
      if (items.length) break
      items.push({ category: 'oversize' })
      out.truncated = true
      if (!fits()) return { error: 'budget_exceeded' }
    }
    if (items.length) out.items = items
    const issued = this.now()
    if (index < rows.length) {
      out.next = next
      out.truncated = true
      this.remember(next, { type: 'page', scope, mark, offset: index, issued })
    }
    if (cursor) this.remember(cursor, { type: 'after', scope, mark, offset: 0, issued })
    return size(out) <= budget ? out : { error: 'budget_exceeded' }
  }
}
