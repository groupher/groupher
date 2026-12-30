import { readFile, realpath } from 'node:fs/promises'
import { fileURLToPath } from 'node:url'

import type { Context } from 'hono'

const client = new URL('../../dist/client/', import.meta.url)
const asset = /^\/assets\/index-[\w-]+\.(?:js|css)$/

/** 隔离控制面仅提供验证页及其入口资源，不开放静态文件目录或场景控制。 */
export function isVerificationPage(path: string) {
  return path === '/verification' || asset.test(path)
}

/** 只读取本工作树已构建的页面，缺少构建时不触发安装或服务启动。 */
export async function verificationPage(c: Context) {
  const path = c.req.path
  if (!isVerificationPage(path)) return c.notFound()
  try {
    const read = async (file: string) => {
      const name = fileURLToPath(new URL(file, client))
      if ((await realpath(name)) !== name) throw new Error()
      return readFile(name, 'utf8')
    }
    const html = await read('index.html')
    c.header('Cache-Control', 'no-store')
    if (path === '/verification')
      return c.html(
        html.replace('<link rel="icon" type="image/svg+xml" href="/favicon.svg" />', ''),
      )
    if (!html.includes('"' + path + '"')) return c.notFound()
    c.header(
      'Content-Type',
      path.endsWith('.js') ? 'text/javascript; charset=utf-8' : 'text/css; charset=utf-8',
    )
    return c.body(await read(path.slice(1)))
  } catch {
    return c.text('验证页面尚未构建，请运行 pnpm --filter @groupher/local-dev-hub build', 503)
  }
}
