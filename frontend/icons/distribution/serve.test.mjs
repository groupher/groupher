import assert from 'node:assert/strict'
import { test } from 'node:test'

import { serveIconResource } from './serve.ts'

function memoryStore(values) {
  return {
    get: async (key) => (Object.hasOwn(values, key) ? new Response(values[key]) : null),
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
