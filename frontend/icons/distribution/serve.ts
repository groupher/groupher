import { iconResourcePath } from './paths.ts'

type StoredObject = { body: ReadableStream; json(): Promise<unknown> }
type AssetStore = { get(key: string): Promise<StoredObject | null> }
type Asset = { hash: string; mediaType: string }
type Release = { inputHash?: string; verified?: boolean; assets: Record<string, Asset> }

const hashPattern = /^[a-f0-9]{64}$/
const immutableSprite = /\.sprite\.([a-f0-9]{64})\.svg$/

const notFound = () => new Response('Not Found', { status: 404 })
const unavailable = () =>
  new Response('Icon resource unavailable', {
    status: 503,
    headers: { 'cache-control': 'no-store' },
  })

/** Stable paths resolve against one release object. Old hashes remain directly addressable. */
export async function serveIconResource(request: Request, store: AssetStore): Promise<Response> {
  const { pathname } = new URL(request.url)
  const resource = iconResourcePath('/icons' + pathname)
  if (!resource) return notFound()
  if (request.method !== 'GET' && request.method !== 'HEAD') {
    return new Response('Method Not Allowed', { status: 405, headers: { allow: 'GET, HEAD' } })
  }

  try {
    const immutable = immutableSprite.exec(resource)?.[1]
    let entry: Asset | undefined
    if (immutable) {
      entry = { hash: immutable, mediaType: 'image/svg+xml' }
    } else {
      const current = await store.get('current.json')
      if (!current) return unavailable()
      const release = (await current.json()) as Release
      if (resource === '/release-ready.json') {
        if (!release.verified || !release.inputHash || !hashPattern.test(release.inputHash)) {
          return unavailable()
        }
        const headers = { 'cache-control': 'no-store', 'content-type': 'application/json' }
        return request.method === 'HEAD'
          ? new Response(null, { headers })
          : new Response(JSON.stringify({ inputHash: release.inputHash }), { headers })
      }
      entry = Object.hasOwn(release.assets, resource) ? release.assets[resource] : undefined
    }
    if (!entry || !hashPattern.test(entry.hash)) return notFound()

    // Keep SVG objects isolated from other asset types in the same store.
    const type = entry.mediaType.split('/')[1]
    const content = await store.get(`objects/${type}/${entry.hash}`)
    if (!content) return immutable ? notFound() : unavailable()
    const etag = `"${entry.hash}"`
    const headers = {
      'cache-control': immutable ? 'public, max-age=31536000, immutable' : 'public, no-cache',
      'content-security-policy': "default-src 'none'; sandbox",
      'content-type': entry.mediaType,
      etag,
      'x-content-type-options': 'nosniff',
    }
    const validators = request.headers.get('if-none-match')?.split(',') ?? []
    if (
      validators.some((value) => value.trim().replace(/^W\//, '') === etag || value.trim() === '*')
    ) {
      await content.body.cancel()
      return new Response(null, { status: 304, headers })
    }
    if (request.method === 'HEAD') {
      await content.body.cancel()
      return new Response(null, { headers })
    }
    return new Response(content.body, { headers })
  } catch {
    return unavailable()
  }
}
