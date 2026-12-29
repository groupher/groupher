import assert from 'node:assert/strict'
import { test } from 'node:test'

import { serveIconResource } from './serve.ts'

function memoryStore(values) {
  return {
    async get(key, options) {
      if (!Object.hasOwn(values, key)) return null
      const body = values[key]
      const etag = String(body)
      if (options?.onlyIf.etagDoesNotMatch === etag) return { etag }
      const response = new Response(body)
      return Object.assign(response, { etag })
    },
  }
}

test('serves one stable release and old immutable resources with distinct caching', async () => {
  const oldHash = 'a'.repeat(64)
  const newHash = 'b'.repeat(64)
  const store = memoryStore({
    'current.json': JSON.stringify({
      assets: { '/lucide.sprite.svg': { hash: newHash, mediaType: 'image/svg+xml' } },
    }),
    [`objects/svg+xml/${oldHash}`]: '<svg id="old"/>',
    [`objects/svg+xml/${newHash}`]: '<svg id="new"/>',
  })

  const stable = new Request('https://icons.groupher.com/lucide.sprite.svg')
  const current = await serveIconResource(stable, store)
  assert.equal(await current.text(), '<svg id="new"/>')
  assert.equal(current.headers.get('cache-control'), 'public, no-cache')

  const conditional = await serveIconResource(
    new Request(stable, { headers: { 'if-none-match': `W/"${newHash}"` } }),
    store,
  )
  assert.equal(conditional.status, 304)

  const old = await serveIconResource(
    new Request(`https://icons.groupher.com/lucide.sprite.${oldHash}.svg`),
    store,
  )
  assert.equal(await old.text(), '<svg id="old"/>')
  assert.match(old.headers.get('cache-control'), /immutable/)
})

test('exposes deployment readiness only for a verified resource input', async () => {
  const request = new Request('https://icons.groupher.com/release-ready.json')
  const inputHash = 'a'.repeat(64)
  const provisional = await serveIconResource(
    request,
    memoryStore({ 'current.json': JSON.stringify({ assets: {}, inputHash, verified: false }) }),
  )
  assert.equal(provisional.status, 503)
  const ready = await serveIconResource(
    request,
    memoryStore({ 'current.json': JSON.stringify({ assets: {}, inputHash, verified: true }) }),
  )
  assert.deepEqual(await ready.json(), { inputHash })
  assert.equal(ready.headers.get('cache-control'), 'no-store')
})

test('stable reads conditionally refresh the cached index and observe a release switch', async () => {
  const oldHash = 'a'.repeat(64)
  const newHash = 'b'.repeat(64)
  const assets = {
    'current.json': JSON.stringify({
      assets: { '/site/close.svg': { hash: oldHash, mediaType: 'image/svg+xml' } },
    }),
    [`objects/svg+xml/${oldHash}`]: '<svg id="old"/>',
    [`objects/svg+xml/${newHash}`]: '<svg id="new"/>',
  }
  const memory = memoryStore(assets)
  let indexBodies = 0
  const store = {
    async get(key, options) {
      const result = await memory.get(key, options)
      if (key === 'current.json' && result?.body) indexBodies++
      return result
    },
  }
  const request = new Request('https://icons.groupher.com/site/close.svg')
  assert.equal(await (await serveIconResource(request, store)).text(), '<svg id="old"/>')
  assert.equal(await (await serveIconResource(request, store)).text(), '<svg id="old"/>')
  assert.equal(indexBodies, 1)
  assets['current.json'] = JSON.stringify({
    assets: { '/site/close.svg': { hash: newHash, mediaType: 'image/svg+xml' } },
  })
  assert.equal(await (await serveIconResource(request, store)).text(), '<svg id="new"/>')
  assert.equal(indexBodies, 2)
})

test('an interrupted publication expires while its pointer stays unchanged', async () => {
  const previous = 'a'.repeat(64)
  const abandoned = 'b'.repeat(64)
  const carried = 'c'.repeat(64)
  const newLogo = 'd'.repeat(64)
  const notice = 'e'.repeat(64)
  const expiresAt = 121_000
  const svg = (hash) => ({ hash, mediaType: 'image/svg+xml' })
  const store = memoryStore({
    'current.json': JSON.stringify({
      verified: false,
      inputHash: abandoned,
      expiresAt,
      lastVerified: previous,
      assets: {
        '/lucide.sprite.svg': svg(abandoned),
        '/lucide/bookmark.svg': svg(carried),
        '/logos/abandoned.svg': svg(newLogo),
        '/licenses/Lucide.txt': { hash: notice, mediaType: 'text/plain' },
      },
    }),
    [`releases/${previous}`]: JSON.stringify({
      verified: true,
      inputHash: previous,
      assets: { '/lucide.sprite.svg': svg(previous) },
    }),
    [`objects/svg+xml/${previous}`]: '<svg id="verified"/>',
    [`objects/svg+xml/${abandoned}`]: '<svg id="abandoned"/>',
    [`objects/svg+xml/${carried}`]: '<svg id="marker"/>',
    [`objects/svg+xml/${newLogo}`]: '<svg id="logo"/>',
    [`objects/plain/${notice}`]: 'notice',
  })
  const get = (path) => serveIconResource(new Request('https://icons.groupher.com' + path), store)
  const originalNow = Date.now
  try {
    Date.now = () => expiresAt - 1
    assert.equal((await get('/release-ready.json')).status, 503)
    assert.equal(await (await get('/lucide.sprite.svg')).text(), '<svg id="abandoned"/>')

    Date.now = () => expiresAt
    assert.deepEqual(await (await get('/release-ready.json')).json(), { inputHash: previous })
    assert.equal(await (await get('/lucide.sprite.svg')).text(), '<svg id="verified"/>')
    assert.equal(await (await get('/lucide/bookmark.svg')).text(), '<svg id="marker"/>')
    assert.equal(await (await get('/licenses/Lucide.txt')).text(), 'notice')
    assert.equal((await get('/logos/abandoned.svg')).status, 404)
    assert.equal(
      await (await get(`/lucide.sprite.${abandoned}.svg`)).text(),
      '<svg id="abandoned"/>',
    )
  } finally {
    Date.now = originalNow
  }
})
