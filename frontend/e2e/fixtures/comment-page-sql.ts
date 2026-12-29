import { expect, type Page, type Request } from '@playwright/test'

import { summarizePageSql, type SqlSample } from './graphql-evidence'
type Operation = {
  name: string
  succeeded: boolean
  sql?: SqlSample
  offsetPage?: number
  afterCursor?: boolean
  configRevision?: number
  viewerIds?: number
}

function sqlSample(header: string | null): SqlSample | undefined {
  if (!header) return
  try {
    const { requestId, status, sqlCount } = JSON.parse(header)
    if (typeof requestId === 'string' && typeof status === 'string' && typeof sqlCount === 'number')
      return { requestId, status, sqlCount }
  } catch {
    return
  }
}

async function operation(request: Request): Promise<Operation> {
  const fallback = { name: 'unknown', succeeded: false }
  try {
    const body = request.postDataJSON()
    const name = body.operationName || body.query?.match(/\b(?:query|mutation)\s+(\w+)/)?.[1]
    const response = await request.response()
    if (!name || !response || !response.ok()) return { ...fallback, name: name || fallback.name }
    const payload = await response.json()
    const header = await response.headerValue('x-groupher-scenario-sql')
    const pagi = body.variables?.pagi
    return {
      name,
      succeeded: Boolean(payload.data && !payload.errors?.length),
      sql: sqlSample(header),
      offsetPage: pagi?.offset?.page,
      afterCursor: pagi?.cursor ? Boolean(pagi.cursor.after) : undefined,
      configRevision: pagi?.offset?.configRevision ?? pagi?.cursor?.configRevision,
      viewerIds: Array.isArray(body.variables?.commentInnerIds)
        ? body.variables.commentInnerIds.length
        : undefined,
    }
  } catch {
    return fallback
  }
}

/** Observe every same-origin GraphQL request started between a click and the next quiet window. */
export async function measureCommentTurn(page: Page, action: () => Promise<void>) {
  const origin = new URL(page.url()).origin
  const requests = new Map<Request, Promise<Operation>>()
  const pending = new Set<Request>()
  let activity = performance.now()
  const onRequest = (request: Request) => {
    const url = new URL(request.url())
    if (url.origin !== origin || url.pathname !== '/graphql') return
    pending.add(request)
    requests.set(request, operation(request))
    activity = performance.now()
  }
  const onFinished = (request: Request) => {
    if (pending.delete(request)) activity = performance.now()
  }

  page.on('request', onRequest)
  page.on('requestfinished', onFinished)
  page.on('requestfailed', onFinished)
  try {
    await action()
    await expect.poll(() => !pending.size && performance.now() - activity >= 500).toBe(true)
    const operations = await Promise.all(requests.values())
    return { operations, pageSql: summarizePageSql(operations) }
  } finally {
    page.off('request', onRequest)
    page.off('requestfinished', onFinished)
    page.off('requestfailed', onFinished)
  }
}
