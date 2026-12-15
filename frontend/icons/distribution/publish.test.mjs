import assert from 'node:assert/strict'
import { test } from 'node:test'

import { publishRelease } from './publish.mjs'

function storeWithPrevious() {
  const blobs = new Map()
  let current = { etag: 'seed', body: '{"assets":{}}' }
  let generation = 0
  return {
    putImmutable: async (key, body) => blobs.set(key, body),
    read: async (key) => blobs.get(key),
    readCurrent: async () => current,
    compareAndSwap: async (expected, body) => {
      if (current?.etag !== expected) return undefined
      const etag = String(++generation)
      current = body ? { etag, body } : undefined
      return etag
    },
  }
}

test('restores the previous complete release after verification fails', async () => {
  const store = storeWithPrevious()
  await assert.rejects(
    publishRelease({
      store,
      resources: new Map([['/manifest.json', '{}']]),
      expected: 'seed',
      verify: async () => {
        throw new Error('probe failed')
      },
    }),
    /probe failed/,
  )
  assert.deepEqual(JSON.parse((await store.readCurrent()).body), { assets: {} })
})

test('an older concurrent publisher cannot replace a newer release', async () => {
  const store = storeWithPrevious()
  const publish = (manifest) =>
    publishRelease({
      store,
      resources: new Map([['/manifest.json', manifest]]),
      expected: 'seed',
      verify: async () => {},
    })
  const outcomes = await Promise.allSettled([publish('{"a":1}'), publish('{"b":2}')])
  assert.equal(outcomes.filter(({ status }) => status === 'fulfilled').length, 1)
  assert.match(outcomes.find(({ status }) => status === 'rejected').reason.message, /changed/)
})

test('rollback retains a new stable file that a client could have saved during publication', async () => {
  const store = storeWithPrevious()
  await assert.rejects(
    publishRelease({
      store,
      expected: 'seed',
      resources: new Map([
        ['/manifest.json', '{}'],
        ['/lucide/bookmark.svg', '<svg/>'],
        ['/logos/new.svg', '<svg/>'],
        ['/licenses/Lucide.txt', 'attribution'],
      ]),
      verify: async () => {
        throw new Error('probe failed')
      },
    }),
    /probe failed/,
  )
  const { assets: current } = JSON.parse((await store.readCurrent()).body)
  assert.equal(current['/lucide/bookmark.svg'].mediaType, 'image/svg+xml')
  assert.equal(current['/manifest.json'], undefined)
  assert.equal(current['/logos/new.svg'], undefined)
  assert.equal(current['/licenses/Lucide.txt'].mediaType, 'text/plain')
})


test('the release stays provisional until the public probe succeeds', async () => {
  const store = storeWithPrevious()
  const inputHash = '1'.repeat(64)
  await publishRelease({
    store,
    resources: new Map([['/manifest.json', '{}']]),
    expected: 'seed',
    inputHash,
    verify: async () => {
      const active = JSON.parse((await store.readCurrent()).body)
      assert.equal(active.inputHash, inputHash)
      assert.equal(active.verified, false)
    },
  })
  assert.equal(JSON.parse((await store.readCurrent()).body).verified, true)
})

test('a successful release drops retired external brands and retains saved Marker paths', async () => {
  const store = storeWithPrevious()
  const files = new Map([
    ['/logos/old.svg', '<svg/>'],
    ['/lucide/bookmark.svg', '<svg/>'],
    ['/licenses/Lucide.txt', 'attribution'],
  ])
  const first = await publishRelease({
    store,
    resources: files,
    expected: 'seed',
    verify: async () => {},
  })
  await publishRelease({
    store,
    resources: new Map([['/manifest.json', '{}']]),
    expected: first,
    verify: async () => {},
  })
  const { assets } = JSON.parse((await store.readCurrent()).body)
  assert.equal(assets['/logos/old.svg'], undefined)
  assert.equal(assets['/lucide/bookmark.svg'].mediaType, 'image/svg+xml')
  assert.equal(assets['/licenses/Lucide.txt'].mediaType, 'text/plain')
})
