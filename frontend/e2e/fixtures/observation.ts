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
  const requests: { startedMs: number; durationMs: number; status: string }[] = []
  try {
    return await observe(stage, () =>
      action(async (read) => {
        const at = performance.now()
        let status = 'failed'
        try {
          const result = await read()
          status = 'passed'
          return result
        } finally {
          requests.push({
            startedMs: Math.round(at - started),
            durationMs: Math.round(performance.now() - at),
            status,
          })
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
