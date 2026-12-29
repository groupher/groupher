import { iconResourcePath } from './paths.ts'

export { iconResourcePath }

const origin = 'https://icons.groupher.com'
const validators = ['if-none-match', 'if-modified-since'] as const

/** Handles only application icon paths and forwards conditional reads without session headers. */
export async function proxyIconResource(
  request: Request,
  fetchAsset: typeof fetch = fetch,
): Promise<Response | undefined> {
  const { pathname } = new URL(request.url)
  if (!pathname.startsWith('/icons/')) return undefined

  const resource = iconResourcePath(pathname)
  if (!resource) return new Response('Not Found', { status: 404 })
  if (request.method !== 'GET' && request.method !== 'HEAD') {
    return new Response('Method Not Allowed', { status: 405, headers: { allow: 'GET, HEAD' } })
  }

  const headers = new Headers()
  for (const name of validators) {
    const value = request.headers.get(name)
    if (value !== null) headers.set(name, value)
  }

  try {
    const upstream = await fetchAsset(origin + resource, {
      headers,
      method: request.method,
      redirect: 'manual',
    })
    if (upstream.status === 404) return new Response('Not Found', { status: 404 })
    if (upstream.status !== 200 && upstream.status !== 304) return unavailable()

    const expectedType = resource.endsWith('.svg')
      ? 'image/svg+xml'
      : resource.endsWith('.json')
        ? 'application/json'
        : resource.endsWith('.png')
          ? 'image/png'
          : 'text/plain'
    const mime = upstream.headers.get('content-type')?.split(';')[0].trim()
    if (upstream.status === 200 && mime !== expectedType) return unavailable()

    const publicHeaders = new Headers({
      'x-content-type-options': 'nosniff',
      'content-security-policy': "default-src 'none'; sandbox",
    })
    for (const name of ['content-type', 'cache-control', 'etag', 'last-modified']) {
      const value = upstream.headers.get(name)
      if (value !== null) publicHeaders.set(name, value)
    }
    return new Response(upstream.body, { status: upstream.status, headers: publicHeaders })
  } catch {
    return unavailable()
  }
}

function unavailable(): Response {
  return new Response('Icon resource unavailable', {
    status: 502,
    headers: { 'cache-control': 'no-store' },
  })
}
