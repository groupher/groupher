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
    'current.json': JSON.stringify({ assets: { '/site/close.svg': { hash: oldHash, mediaType: 'image/svg+xml' } } }),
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
  assets['current.json'] = JSON.stringify({ assets: { '/site/close.svg': { hash: newHash, mediaType: 'image/svg+xml' } } })
  assert.equal(await (await serveIconResource(request, store)).text(), '<svg id="new"/>')
  assert.equal(indexBodies, 2)
})
