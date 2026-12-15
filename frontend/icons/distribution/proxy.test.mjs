import assert from 'node:assert/strict'
import { test } from 'node:test'

import { proxyIconResource } from './proxy.ts'

test('forwards only conditional public asset reads', async () => {
  const result = await proxyIconResource(
    new Request('https://groupher.com/icons/lucide/bookmark.svg?unused=1', {
      headers: { 'if-none-match': '"a"', cookie: 'session=secret', authorization: 'secret' },
    }),
    async (url, init) => {
      assert.equal(url, 'https://icons.groupher.com/lucide/bookmark.svg')
      assert.deepEqual([...init.headers], [['if-none-match', '"a"']])
      assert.equal(init.redirect, 'manual')
      return new Response(null, { status: 304, headers: { etag: '"a"', 'set-cookie': 'secret' } })
    },
  )
  assert.equal(result.status, 304)
  assert.equal(result.headers.get('etag'), '"a"')
  assert.equal(result.headers.get('set-cookie'), null)
})

test('rejects internal paths, redirects and incorrect asset content types', async () => {
  const site = 'https://groupher.com'
  const miss = await proxyIconResource(new Request(site + '/icons/gallery-audit'))
  assert.equal(miss.status, 404)
  const post = await proxyIconResource(new Request(site + '/icons/manifest.json', { method: 'POST' }))
  assert.equal(post.status, 405)

  for (const originResponse of [
    new Response(null, { status: 302, headers: { location: '/gallery-audit' } }),
    new Response('<html>', { headers: { 'content-type': 'text/html' } }),
  ]) {
    const result = await proxyIconResource(
      new Request(site + '/icons/manifest.json'),
      async () => originResponse,
    )
    assert.equal(result.status, 502)
  }
})
