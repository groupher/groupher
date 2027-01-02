import { test } from '@playwright/test'

/** 只记录阶段和耗时，不附带请求、响应、令牌或业务内容。 */
export async function observe<T>(stage: string, action: () => Promise<T>): Promise<T> {
  const started = performance.now()
  let status = 'failed'
  try {
    const result = await test.step(stage, action)
    status = 'passed'
    return result
  } finally {
    await test.info().attach('scenario.observation', {
      contentType: 'application/json',
      body: JSON.stringify({ stage, status, durationMs: Math.round(performance.now() - started) }),
    })
  }
}

/** 首次命中是客户端观测时间，不能据此推断任务入队或消费时间。 */
export async function observePoll<T>(
  stage: string,
  action: (sample: <R>(read: () => Promise<R>) => Promise<R>) => Promise<T>,
): Promise<T> {
  const started = performance.now()
  const requests: {
    startedMs: number
    durationMs: number | null
    status: 'pending' | 'passed' | 'failed'
  }[] = []
  try {
    return await observe(stage, () =>
      action(async (read) => {
        const at = performance.now()
        const request: (typeof requests)[number] = {
          startedMs: Math.round(at - started),
          durationMs: null,
          status: 'pending',
        }
        requests.push(request)
        try {
          const result = await read()
          request.status = 'passed'
          return result
        } catch (error) {
          request.status = 'failed'
          throw error
        } finally {
          request.durationMs = Math.round(performance.now() - at)
        }
      }),
    )
  } finally {
    await test.info().attach('scenario.poll', {
      contentType: 'application/json',
      body: JSON.stringify({ stage, requests }),
    })
  }
}

/** 仅汇总origin/状态和首末时点；诊断不采集正文、查询、Cookie或headers。 */
export function observeRequestOrigins(context: import('@playwright/test').BrowserContext) {
  const observedFrom = new Date().toISOString()
  const origins: Record<
    string,
    {
      requests: number
      responses: Record<string, number>
      firstRequestAt?: string
      lastRequestAt?: string
    }
  > = {}
  const events: object[] = []
  const safe = (value: string) =>
    value
      .replace(/Bearer\s+[A-Za-z0-9._-]+/g, 'Bearer [redacted]')
      .replace(/\b[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\b/g, '[redacted JWT]')
      .replace(/grp_[A-Za-z0-9_-]+/g, '[redacted API token]')
  const record = (event: object) => events.push({ at: new Date().toISOString(), ...event })
  if (process.env.SCENARIO_BROWSER_DIAGNOSTICS === '1')
    context.on('page', (page) => {
      page.on('console', (message) => {
        if (['error', 'warning'].includes(message.type()))
          record({
            event: 'console',
            type: message.type(),
            message: safe(message.text()).slice(0, 3000),
          })
      })
      page.on('pageerror', (error) =>
        record({
          event: 'pageerror',
          name: error.name,
          message: safe(error.message),
          stack: safe(error.stack || '').slice(0, 4000),
        }),
      )
      page.on('requestfailed', (request) => {
        const url = new URL(request.url())
        record({
          event: 'requestfailed',
          origin: url.origin,
          path: url.pathname,
          error: request.failure()?.errorText,
        })
      })
      page.on('response', (response) => {
        if (response.status() >= 400) {
          const url = new URL(response.url())
          record({
            event: 'response-error',
            origin: url.origin,
            path: url.pathname,
            status: response.status(),
          })
        }
      })
      page.on('domcontentloaded', () => record({ event: 'domcontentloaded' }))
      page.on('load', () => record({ event: 'load' }))
    })
  context.on('request', (request) => {
    const origin = new URL(request.url()).origin
    origins[origin] ??= { requests: 0, responses: {} }
    const at = new Date().toISOString()
    origins[origin].firstRequestAt ??= at
    origins[origin].lastRequestAt = at
    origins[origin].requests++
  })
  context.on('response', (response) => {
    const origin = new URL(response.url()).origin
    origins[origin] ??= { requests: 0, responses: {} }
    const status = String(response.status())
    origins[origin].responses[status] = (origins[origin].responses[status] || 0) + 1
  })
  return async () => {
    await test.info().attach('scenario.request-origins', {
      contentType: 'application/json',
      body: JSON.stringify(origins),
    })
    if (process.env.SCENARIO_BROWSER_DIAGNOSTICS === '1')
      await test.info().attach('scenario.browser-events', {
        contentType: 'application/json',
        body: JSON.stringify({ observedFrom, recordedUntil: new Date().toISOString(), events }),
      })
  }
}
