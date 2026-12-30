/**
 * 记录归档处理阶段和耗时，限制上游请求及正文读取时间。
 *
 * 请求阶段 -> 固定状态与耗时 -> 服务日志
 */
import { randomUUID } from 'node:crypto'

type Phase = 'claim' | 'verify' | 'delegation' | 'authorize' | 'read_validate' | 'r2' | 'register'
type Outcome =
  | 'start'
  | 'headers'
  | 'complete'
  | 'timeout'
  | 'redirect'
  | 'service_error'
  | 'invalid_response'
  | 'invalid_input'
  | 'unavailable'
  | 'denied'
  | 'limit'
  | 'storage_error'

// 每次上传使用独立的服务端随机标识。日志只允许固定枚举、状态码和耗时。
export class ArchiveTrace {
  private readonly requestId = randomUUID()
  private phase: Phase = 'verify'
  private start = Date.now()

  begin(phase: Phase) {
    this.phase = phase
    this.start = Date.now()
    this.record('start')
  }

  record(outcome: Outcome, status?: number) {
    const value = {
      event: this.phase === 'claim' ? 'import_claim' : 'import_archive',
      requestId: this.requestId,
      phase: this.phase,
      outcome,
      elapsedMs: Date.now() - this.start,
      ...(status !== undefined &&
        Number.isInteger(status) &&
        status >= 100 &&
        status <= 599 && { status }),
    }
    if (outcome === 'start' || outcome === 'headers' || outcome === 'complete') console.info(value)
    else console.warn(value)
  }
}

/** 识别超时和中止异常，供归档阶段归类失败。 */
export const isTimeout = (error: unknown) =>
  error instanceof Error && (error.name === 'TimeoutError' || error.name === 'AbortError')

// 同一时限覆盖请求头和正文。即使上游或替身忽略 AbortSignal，调用方也会按时返回。
/** 为请求和正文读取共用 15 秒期限，超时后通知操作中止并拒绝等待。 */
export const bounded = async <T>(operation: (signal: AbortSignal) => Promise<T>): Promise<T> => {
  const controller = new AbortController()
  let timer: ReturnType<typeof setTimeout> | undefined
  const timeout = new Promise<never>((_, reject) => {
    timer = setTimeout(() => {
      const error = new DOMException('Import deadline exceeded', 'TimeoutError')
      controller.abort(error)
      reject(error)
    }, 15_000)
  })
  try {
    return await Promise.race([operation(controller.signal), timeout])
  } finally {
    clearTimeout(timer)
  }
}
