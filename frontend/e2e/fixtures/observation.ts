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
