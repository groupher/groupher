import assert from 'node:assert/strict'
import { test } from 'node:test'

import { publishRelease } from './publish.mjs'

function storeWithPrevious() {
  const blobs = new Map()
  let current = { etag: 'seed', body: '{}' }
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
  assert.deepEqual(JSON.parse((await store.readCurrent()).body), {})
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
      ]),
      verify: async () => {
        throw new Error('probe failed')
      },
    }),
    /probe failed/,
  )
  const current = JSON.parse((await store.readCurrent()).body)
  assert.equal(current['/lucide/bookmark.svg'].mediaType, 'image/svg+xml')
  assert.equal(current['/manifest.json'], undefined)
})
