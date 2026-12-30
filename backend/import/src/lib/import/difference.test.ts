import type { R2Bucket } from '@cloudflare/workers-types'
import { expect, it, vi } from 'vitest'

import { createApp } from '../../app'
import { sha256 } from './core/preview-store/previewStore'
import { differenceBody } from './difference'
import { normalizedDigest } from './threads/docs/dataset'

const instanceId = 'import-00000000-0000-4000-8000-000000000001-analyze-1'
const contentKey = 'docs/intro.md'
const root = 'import/previews/' + instanceId + '/dataset/'
const bodyRef = 'bodies/' + sha256(contentKey) + '.json'
const paragraph = (text: string) => ({ type: 'p', children: [{ text }] })
const setup = (body: unknown[] = [paragraph('正文')], image = false, overrides = {}) => {
  const normalizedContentDigest = normalizedDigest(body, image)
  const item = {
    contentKey,
    bodyRef,
    normalizedContentDigest,
    assetKeys: image ? ['diagram'] : [],
    ...overrides,
  }
  const manifest = JSON.stringify({ schemaVersion: 2, codecVersion: 'plate-v1', contents: [item] })
  const objects = new Map([
    [root + 'manifest.json', manifest],
    [root + bodyRef, JSON.stringify(body)],
  ])
  const get = vi.fn(async (key: string) => {
    const value = objects.get(key)
    return value ? Object.assign(new Response(value), { size: Buffer.byteLength(value) }) : null
  })
  const bucket = { get } as unknown as R2Bucket
  const input = {
    instanceId,
    contentKey,
    normalizedContentDigest,
    datasetDigest: sha256(manifest),
    expiresAt: '2099-01-01T00:00:00Z',
  }
  const request = (payload: unknown = input) =>
    new Request('https://import.test/internal/import/difference-body', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(payload),
    })
  const read = (payload: unknown = input) => differenceBody(request(payload), bucket)
  return { get, input, read, objects, request, bucket }
}

it('returns only plain text from the pinned manifest and body, without image or link metadata', async () => {
  const { read, get } = setup(
    [
      paragraph('先'),
      { type: 'img', assetKey: 'diagram', children: [{ text: '' }] },
      paragraph('后'),
    ],
    true,
  )
  const response = await read()
  expect(response.status).toBe(200)
  expect(await response.json()).toEqual({ text: '先\n[图片]\n后', truncated: false })
  expect(get.mock.calls).toEqual([[root + 'manifest.json'], [root + bodyRef]])
})

it('bounds text at complete UTF-8 characters', async () => {
  const text = 'a'.repeat(65535)
  const { read } = setup([paragraph(text + '图')])
  expect(await (await read()).json()).toEqual({ text, truncated: true })
})

it('rejects caller paths, malformed identities, expired requests and untrusted service principals before storage', async () => {
  const { read, input, get, bucket, request } = setup()
  for (const extra of [
    { path: 'secret' },
    { instanceId: '../other' },
    { instanceId: instanceId.replace('analyze', 'apply') },
    { datasetDigest: 'bad' },
    { expiresAt: 'invalid' },
  ]) {
    expect((await read({ ...input, ...extra })).status).toBe(400)
  }
  expect((await read({ ...input, expiresAt: '2000-01-01T00:00:00Z' })).status).toBe(409)
  const verify = vi.fn(async (_token: string, scope: string) => ({
    audience: 'worker:import-api',
    subject: 'service:phoenix',
    scopes: new Set([scope]),
    tokenId: 'opaque',
  }))
  const app = createApp({
    dispatchTokenVerifier: { verify },
    handlers: { differenceBody: (req) => differenceBody(req, bucket) },
  })
  expect((await app.fetch(request())).status).toBe(401)
  const delegated = request()
  delegated.headers.set('authorization', 'Bearer service')
  delegated.headers.set('x-groupher-user-authorization', 'Bearer user')
  expect((await app.fetch(delegated)).status).toBe(401)
  const authorized = request()
  authorized.headers.set('authorization', 'Bearer service')
  verify.mockRejectedValueOnce(new Error('forbidden'))
  expect((await app.fetch(authorized)).status).toBe(401)
  expect(get).not.toHaveBeenCalled()
  const accepted = await app.fetch(authorized)
  expect(accepted.status).toBe(200)
  expect(accepted.headers.get('cache-control')).toBe('private, no-store')
  expect(verify).toHaveBeenLastCalledWith('service', 'import:dispatch')
})

it('rejects cross-instance, tampered manifest, caller digest and changed body', async () => {
  const { read, input, objects, get } = setup()
  expect(
    (await read({ ...input, instanceId: instanceId.replace('analyze-1', 'analyze-2') })).status,
  ).toBe(404)
  expect((await read({ ...input, datasetDigest: 'a'.repeat(64) })).status).toBe(409)
  expect((await read({ ...input, normalizedContentDigest: 'b'.repeat(64) })).status).toBe(409)
  expect(get).toHaveBeenCalledTimes(3)
  objects.set(root + bodyRef, JSON.stringify([paragraph('different')]))
  expect((await read()).status).toBe(409)
  objects.delete(root + bodyRef)
  expect((await read()).status).toBe(404)
})

it('rejects even a digest-matched manifest pointing to an unrelated object', async () => {
  const { read, get } = setup([paragraph('正文')], false, {
    bodyRef: 'bodies/' + 'a'.repeat(64) + '.json',
  })
  expect((await read()).status).toBe(409)
  expect(get).toHaveBeenCalledOnce()
})

it('rechecks expiry after fetching the body', async () => {
  const { read, input } = setup()
  const now = vi.spyOn(Date, 'now')
  now.mockReturnValueOnce(0).mockReturnValueOnce(0).mockReturnValue(Date.parse(input.expiresAt))
  expect((await read()).status).toBe(409)
})

it('rejects duplicate fields, path overrides, and oversized request bodies without touching R2', async () => {
  const { bucket, input, get } = setup()
  const raw = JSON.stringify(input)
  for (const body of [raw.slice(0, -1) + ',"contentKey":"other"}', raw + ' '.repeat(4096)]) {
    const request = new Request('https://import.test/internal/import/difference-body', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body,
    })
    expect((await differenceBody(request, bucket)).status).toBe(400)
  }
  expect(get).not.toHaveBeenCalled()
})

it('keeps actual link text while excluding the destination metadata', async () => {
  const { read } = setup([
    {
      type: 'p',
      children: [
        { type: 'a', target: { contentKey: 'private-target' }, children: [{ text: '指南' }] },
      ],
    },
  ])
  expect(await (await read()).json()).toEqual({ text: '指南', truncated: false })
})
