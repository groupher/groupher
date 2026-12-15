import { iconResourcePath } from './paths.ts'
import { restoreVerifiedResources } from './release-assets.ts'

type ObjectMetadata = { etag: string }
type StoredObject = ObjectMetadata & { body: ReadableStream; json(): Promise<unknown> }
type AssetStore = {
  get(key: string): Promise<StoredObject | null>
  get(
    key: string,
    options: { onlyIf: { etagDoesNotMatch: string } },
  ): Promise<ObjectMetadata | StoredObject | null>
}
type Asset = { hash: string; mediaType: string }
type Release = {
  inputHash?: string
  verified?: boolean
  expiresAt?: number
  lastVerified?: string
  assets: Record<string, Asset>
}

const releaseCache = new WeakMap<AssetStore, { etag: string; release: Release }>()
const restoredReleases = new WeakMap<Release, Release>()

async function readRelease(store: AssetStore): Promise<Release | undefined> {
  const cached = releaseCache.get(store)
  const object = cached
    ? await store.get('current.json', { onlyIf: { etagDoesNotMatch: cached.etag } })
    : await store.get('current.json')
  if (!object) return undefined
  if (!('body' in object)) return cached?.etag === object.etag ? cached.release : undefined

  const release = (await (object as StoredObject).json()) as Release
  releaseCache.set(store, { etag: object.etag, release })
  return release
}

const hashPattern = /^[a-f0-9]{64}$/
const immutableSprite = /\.sprite\.([a-f0-9]{64})\.svg$/

async function readActiveRelease(store: AssetStore): Promise<Release | undefined> {
  const candidate = await readRelease(store)
  if (candidate?.verified !== false || Date.now() < (candidate.expiresAt ?? 0)) return candidate

  const restored = restoredReleases.get(candidate)
  if (restored) return restored

  let baseline: Release = { assets: {} }
  if (candidate.lastVerified) {
    if (!hashPattern.test(candidate.lastVerified)) return undefined
    const saved = await store.get(`releases/${candidate.lastVerified}`)
    if (!saved) return undefined
    baseline = (await saved.json()) as Release
    if (!baseline.verified) return undefined
  }
  const release = {
    ...baseline,
    assets: restoreVerifiedResources(baseline.assets, candidate.assets),
  }
  restoredReleases.set(candidate, release)
  return release
}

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
      const release = await readActiveRelease(store)
      if (!release) return unavailable()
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
