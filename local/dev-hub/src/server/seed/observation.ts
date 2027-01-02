import { createHash } from 'node:crypto'
import { appendFileSync } from 'node:fs'

/** 只登记操作、隔离run摘要与耗时，不写令牌、请求参数或响应内容。 */
export async function measureSeed<T>(
  run: string,
  operation: string,
  action: () => Promise<T>,
): Promise<T> {
  const startedAt = Date.now()
  const started = performance.now()
  let status = 'failed'
  try {
    const result = await action()
    status = 'passed'
    return result
  } finally {
    const file = process.env.SCENARIO_SEED_LEDGER
    if (file)
      appendFileSync(
        file,
        JSON.stringify({
          runHash: createHash('sha256').update(run).digest('hex'),
          operation,
          startedAt,
          durationMs: Math.round(performance.now() - started),
          status,
        }) + '\n',
      )
  }
}
