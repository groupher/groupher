import { createHash } from 'node:crypto'
import { mkdtemp, readFile, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import path from 'node:path'

import { afterEach, beforeEach, describe, expect, it } from 'vitest'

import { createApp } from './app'
import { localDocImages } from './doc-image-local'
import { handleDocImage } from './doc-images'
import { LocalObjectStore } from './local-storage'

const png = readFile(new URL('../../../docs/import/m3-0/a/B/assets/setup.png', import.meta.url))

describe('private Docs image storage', () => {
  let root: string
  const key = crypto.randomUUID()

  beforeEach(async () => {
    root = await mkdtemp(path.join(tmpdir(), 'docs-images-'))
  })

  afterEach(async () => {
    await rm(root, { recursive: true, force: true })
  })

  const request = async (method: string, body?: Buffer) => {
    const bytes = body ?? (await png)
    return new Request('https://assets.test/internal/assets/docs-import/' + key, {
      method,
      headers: {
        'content-type': 'image/png',
        'x-content-sha256': createHash('sha256').update(bytes).digest('hex'),
      },
      body: method === 'PUT' ? new Uint8Array(bytes) : null,
    })
  }

  it('isolates the original bytes from ordinary objects and preserves immutable replay', async () => {
    const store = localDocImages(root)
    expect((await handleDocImage(await request('PUT'), key, store)).status).toBe(201)
    expect((await handleDocImage(await request('PUT'), key, store)).status).toBe(200)
    expect(await new LocalObjectStore(root).headObject(key)).toBeNull()

    const response = await handleDocImage(await request('GET'), key, store)
    expect(response.headers.get('cache-control')).toBe('private, no-store')
    expect(Buffer.from(await response.arrayBuffer())).toEqual(await png)
    const wrong = await request('GET', Buffer.from('incorrect'))
    expect((await handleDocImage(wrong, key, store)).status).toBe(404)
  })

  it('discards concurrent writes and refuses a delayed upload after deletion', async () => {
    const first = localDocImages(root)
    const second = localDocImages(root)
    await Promise.all([
      handleDocImage(await request('PUT'), key, first),
      handleDocImage(await request('DELETE'), key, second),
    ])
    expect(await first.get(key)).toBeNull()
    expect((await handleDocImage(await request('PUT'), key, first)).status).toBe(409)
    expect((await handleDocImage(await request('DELETE'), key, second)).status).toBe(204)
    expect(await first.get(key)).toBeNull()
  })

  it('preserves the object after a failed deletion and retries the same key', async () => {
    const store = localDocImages(root)
    expect((await handleDocImage(await request('PUT'), key, store)).status).toBe(201)
    const unavailable = {
      ...store,
      discard: async () => {
        throw new Error('storage offline')
      },
    }
    expect((await handleDocImage(await request('DELETE'), key, unavailable)).status).toBe(503)
    expect(await store.get(key)).toEqual(await png)
    expect((await handleDocImage(await request('DELETE'), key, store)).status).toBe(204)
    expect(await store.get(key)).toBeNull()
  })

  it('rejects corrupted images even when the claimed digest matches the corrupted bytes', async () => {
    const bytes = Buffer.from(await png)
    bytes[42] ^= 1
    const store = localDocImages(root)
    expect((await handleDocImage(await request('PUT', bytes), key, store)).status).toBe(422)
    expect((await handleDocImage(await request('PUT'), '../other', store)).status).toBe(400)
    expect(await store.get(key)).toBeNull()
  })

  it('requires scoped service authentication before reading private bytes', async () => {
    const app = createApp({
      environment: { ASSETS_HUB_RUNTIME: 'local', ASSETS_HUB_LOCAL_STORAGE_DIR: root },
    })
    for (const method of ['PUT', 'GET', 'DELETE']) {
      expect((await app.fetch(await request(method))).status).toBe(401)
    }
  })
})
