import assert from 'node:assert/strict'
import { test } from 'node:test'

import { publishRelease } from './publish.mjs'
import { serveIconResource } from './serve.ts'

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
      current = body ? { etag, body, uploadedAt: Date.now() } : undefined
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

test('a failed takeover restores the last verified release instead of an abandoned candidate', async () => {
  const store = storeWithPrevious()
  const verified = await publishRelease({
    store,
    resources: new Map([['/manifest.json', '{"release":"verified"}']]),
    expected: 'seed',
    inputHash: 'a'.repeat(64),
    verify: async () => {},
  })

  let unblock
  let provisional
  const paused = new Promise((resolve) => {
    unblock = resolve
  })
  const started = new Promise((resolve) => {
    provisional = resolve
  })
  const inFlight = publishRelease({
    store,
    resources: new Map([['/lucide/bookmark.svg', '<svg id="a"/>']]),
    expected: verified,
    inputHash: 'b'.repeat(64),
    verify: async () => {
      provisional()
      await paused
    },
  })
  const abandoned = assert.rejects(inFlight, /changed while verifying/)
  await started

  const etag = (await store.readCurrent()).etag
  await assert.rejects(
    publishRelease({
      store,
      resources: new Map([['/lucide/star.svg', '<svg id="b"/>']]),
      expected: etag,
      inputHash: 'c'.repeat(64),
      verify: async () => {
        throw new Error('takeover probe failed')
      },
    }),
    /takeover probe failed/,
  )
  unblock()
  await abandoned

  const release = JSON.parse((await store.readCurrent()).body)
  assert.equal(release.inputHash, 'a'.repeat(64))
  assert.equal(release.verified, true)
  assert.ok(release.assets['/manifest.json'])
  assert.ok(release.assets['/lucide/bookmark.svg'])
  assert.ok(release.assets['/lucide/star.svg'])
})

test('a probe that finishes after the verification window cannot promote its release', async () => {
  const store = storeWithPrevious()
  const originalNow = Date.now
  let now = 1_000
  try {
    Date.now = () => now
    await assert.rejects(
      publishRelease({
        store,
        resources: new Map([['/manifest.json', '{}']]),
        expected: 'seed',
        verify: async () => {
          now = JSON.parse((await store.readCurrent()).body).expiresAt
        },
      }),
      /verification window expired/,
    )
    assert.deepEqual(JSON.parse((await store.readCurrent()).body), { assets: {} })
  } finally {
    Date.now = originalNow
  }
})

test('a late committed candidate stays hidden and its successor retains the verified marker bytes', async () => {
  const store = storeWithPrevious()
  const originalNow = Date.now
  let now = 1_000
  let duringCommit
  const cas = store.compareAndSwap
  const oldHash = 'a'.repeat(64)
  const lateHash = 'b'.repeat(64)
  const nextHash = 'c'.repeat(64)
  const marker = '/lucide/star.svg'
  const notice = '/licenses/Lucide.txt'
  const carried = '/lucide/bookmark.svg'
  const options = (inputHash, resources, expected) => ({
    store,
    inputHash,
    resources: new Map(resources),
    expected,
    verify: async () => {},
  })
  const worker = {
    async get(key, conditional) {
      const current = key === 'current.json' ? await store.readCurrent() : undefined
      if (current && conditional?.onlyIf.etagDoesNotMatch === current.etag) {
        return { etag: current.etag }
      }
      const body = current?.body ?? (await store.read(key))
      return body
        ? Object.assign(new Response(body), {
            etag: current?.etag ?? key,
            uploaded: new Date(current?.uploadedAt ?? now),
          })
        : null
    },
  }
  const get = (path) => serveIconResource(new Request('https://icons.groupher.com' + path), worker)
  try {
    Date.now = () => now
    const verified = await publishRelease(
      options(
        oldHash,
        [
          [marker, '<svg id="old"/>'],
          [notice, 'old notice'],
        ],
        'seed',
      ),
    )
    store.compareAndSwap = async (expected, body) => {
      const candidate = JSON.parse(body)
      if (candidate.inputHash === lateHash && candidate.verified) {
        assert.equal(now, candidate.expiresAt - 1)
        now = candidate.expiresAt
        duringCommit = await (await get('/release-ready.json')).json()
      }
      return cas(expected, body)
    }

    await assert.rejects(
      publishRelease({
        ...options(
          lateHash,
          [
            [marker, '<svg id="late"/>'],
            [notice, 'late notice'],
            [carried, '<svg id="carried"/>'],
          ],
          verified,
        ),
        verify: async () => {
          now = JSON.parse((await store.readCurrent()).body).expiresAt - 1
        },
      }),
      /expired before the pointer committed/,
    )
    assert.deepEqual(duringCommit, { inputHash: oldHash })
    assert.deepEqual(await (await get('/release-ready.json')).json(), { inputHash: oldHash })
    assert.equal(await (await get(marker)).text(), '<svg id="old"/>')

    const late = await store.readCurrent()
    await publishRelease(options(nextHash, [['/manifest.json', '{}']], late.etag))
    assert.deepEqual(await (await get('/release-ready.json')).json(), { inputHash: nextHash })
    assert.equal(await (await get(marker)).text(), '<svg id="old"/>')
    assert.equal(await (await get(notice)).text(), 'old notice')
    assert.equal(await (await get(carried)).text(), '<svg id="carried"/>')
  } finally {
    Date.now = originalNow
  }
})
