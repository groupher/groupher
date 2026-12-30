import { Worker } from 'node:worker_threads'

import { Hono } from 'hono'

import type { VerificationDetail, VerificationIndex } from '../shared/verification.ts'
import { verificationDependencies } from './verification-dependencies.ts'

type Query = { id: string; attempt: number } | undefined
type Result = VerificationDetail | VerificationIndex | null
function read(root: string, query: Query): Promise<Result> {
  return new Promise((resolve, reject) => {
    const worker = new Worker(new URL('./verification-worker.ts', import.meta.url), {
      workerData: { root, query },
    })
    const timer = setTimeout(() => {
      reject(new Error('读取超时'))
      void worker.terminate()
    }, 15000)
    worker.once('message', (value) => {
      clearTimeout(timer)
      resolve(value)
    })
    worker.once('error', (error) => {
      clearTimeout(timer)
      reject(error)
    })
    worker.once('exit', () => {
      clearTimeout(timer)
      reject(new Error('读取中断'))
    })
  })
}

/** 仅向当前 Hub 暴露本 checkout 的验证结果，无写入、导入和执行能力。 */
export function verificationRoutes(root: string) {
  const app = new Hono()
  const inFlight = new Map<string, Promise<Result>>()
  async function load(query?: Query) {
    const key = JSON.stringify(query ?? {})
    const pending = inFlight.get(key)
    if (pending) return pending
    if (inFlight.size >= 4) throw new Error('读取繁忙')
    const request = read(root, query).finally(() => inFlight.delete(key))
    inFlight.set(key, request)
    return request
  }
  for (const path of ['/verifications', '/verifications/*', '/verification-dependencies'])
    app.use(path, async (c, next) => {
      c.header('Cache-Control', 'no-store')
      if (c.req.method !== 'GET') return c.json({ error: '验证记录只读' }, 405)
      await next()
    })
  app.onError((_e, c) => c.json({ error: '验证记录暂时不可用' }, 503))
  app.get('/verifications', async (c) => {
    if (new URL(c.req.url).search) return c.json({ error: '不支持指定工作树' }, 400)
    return c.json(await load())
  })
  app.get('/verifications/:id/:attempt', async (c) => {
    const { id, attempt } = c.req.param()
    if (
      new URL(c.req.url).search ||
      !/^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/.test(id) ||
      !/^\d{1,9}$/.test(attempt) ||
      String(Number(attempt)) !== attempt ||
      Number(attempt) < 1
    )
      return c.json({ error: '无效运行编号' }, 400)
    const detail = await load({ id, attempt: Number(attempt) })
    return detail ? c.json(detail) : c.json({ error: '验证记录不可用' }, 404)
  })
  app.all('/verifications/*', (c) => c.json({ error: '验证记录不可用' }, 404))
  app.get('/verification-dependencies', async (c) => {
    const params = new URL(c.req.url).searchParams
    for (const [name, value] of params) {
      if (
        !['id', 'baseline', 'module'].includes(name) ||
        params.getAll(name).length !== 1 ||
        value.length > 240
      )
        return c.json({ error: '无效对照条件' }, 400)
    }
    return c.json(await verificationDependencies(root, Object.fromEntries(params)))
  })
  return app
}
