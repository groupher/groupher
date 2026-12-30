import { createHmac } from 'node:crypto'
import { readFileSync } from 'node:fs'
import { URL as NodeURL } from 'node:url'

import type { R2Bucket } from '@cloudflare/workers-types'
import type { WorkflowEvent, WorkflowStep } from 'cloudflare:workers'
import { createFiles } from 'files-sdk'
import { memory } from 'files-sdk/memory'
import { zip } from 'files-sdk/zip'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'

import { runImportApply } from '../../../workers/importApply'
import { createApp } from '../../app'
import { packageFile, uploadArchive } from './archive'
import { createR2PreviewStore } from './core/preview-store/cloudflare'
import { sha256 } from './core/preview-store/previewStore'
import { workflowInstanceId, type Dispatch } from './core/workflowInstance'
import { readFrozenPlan, savePreview } from './preview'
import { archiveDataset } from './threads/docs/archiveDataset'
import { uploadAsset } from './transport/phoenix/attempt'

vi.mock('cloudflare:workflows', () => ({ NonRetryableError: class extends Error {} }))
vi.mock('@groupher/service/auth', async (original) => ({
  ...(await original<typeof import('@groupher/service/auth')>()),
  createServiceAuthClientFromEnv: () => ({ getToken: async () => 'service-token' }),
}))

const jobId = 'd4ad6ae9-7c8c-43e6-8962-c9e6cb0ab79c'
const attempt = { jobId, phase: 'analyze', attempt: 1 } as const
const instanceId = workflowInstanceId(attempt)
const secret = 'test-secret'
const communityRef = 'cm_' + 'a'.repeat(32)
const grant = { communityId: 42, actorId: 19, sourceKey: 'product-manual' }
const fetcher = vi.fn()
const objects = new Map<string, ArrayBuffer>()
const bucket = {
  head: async (key: string) => (objects.has(key) ? { key } : null),
  get: async (key: string) => {
    const data = objects.get(key)
    return data
      ? Object.assign(new Response(data), {
          key,
          size: data.byteLength,
          uploaded: new Date(),
          etag: 'stored',
        })
      : null
  },
  put: async (key: string, data: BodyInit, options?: { onlyIf?: { etagDoesNotMatch: string } }) => {
    const bytes = await new Response(data).arrayBuffer()
    if (key.startsWith('import/previews/')) expect(options?.onlyIf?.etagDoesNotMatch).toBe('*')
    if (objects.has(key)) return null
    objects.set(key, bytes)
    return { key, etag: 'stored' }
  },
} as unknown as R2Bucket

beforeEach(() => {
  objects.clear()
  vi.stubEnv('PHOENIX_GRAPHQL_ENDPOINT', 'https://api.test/graphql')
  vi.stubGlobal('fetch', fetcher)
})
afterEach(() => {
  vi.useRealTimers()
  vi.unstubAllGlobals()
  vi.unstubAllEnvs()
})

const file = (sample: string, path: string) =>
  readFileSync(
    new NodeURL('../../../../../docs/import/m3-0/a/' + sample + '/' + path, import.meta.url),
  )

const archive = async (sample: string, image?: Buffer, pageTitle?: string) => {
  const manifest = JSON.parse(file(sample, 'manifest.json').toString())
  const paths = [
    'manifest.json',
    ...manifest.contents.map((item: { path: string }) => item.path),
    ...manifest.assets.map((item: { path: string }) => item.path),
  ]
  const initial = Object.fromEntries(paths.map((path) => [path, file(sample, path)]))
  if (image) {
    initial[manifest.assets[0].path] = image
    manifest.assets[0].digest = sha256(image)
    initial['manifest.json'] = Buffer.from(JSON.stringify(manifest))
  }
  if (pageTitle) {
    manifest.collections[0].tabs[0].groups[0].pages[0].title = pageTitle
    initial['manifest.json'] = Buffer.from(JSON.stringify(manifest))
  }
  const files = createFiles({
    adapter: memory({
      initial,
    }),
    plugins: [zip()],
  })
  return new Response(files.zip(paths)).arrayBuffer()
}

it.each([85, 86, 100])('原生包保留 %i 个中文字符的页面标题和正文标题', async (length) => {
  const title = '文'.repeat(length)
  const bytes = await archive('A', undefined, title)
  const artifactRef = 'import/uploads/' + jobId + '.zip'
  objects.set(artifactRef, bytes)
  const store = createR2PreviewStore(bucket)
  const dataset = await archiveDataset(bucket, store, instanceId, {
    platform: 'archive',
    sourceKey: grant.sourceKey,
    artifactRef,
    digest: sha256(new Uint8Array(bytes)),
  })
  expect(dataset.contents[0].title).toBe(title)
  const page = dataset.collections[0].tabs[0].groups[0].pages[0]
  expect(page.title).toBe(title)
  expect(dataset.diagnostics).toEqual([])
})

const upload = (
  bytes: ArrayBuffer,
  query = 'communityRef=' + communityRef + '&sourceKey=product-manual',
) =>
  uploadArchive(
    new Request('https://import.test/api/docs/import/archives?' + query, {
      method: 'POST',
      headers: { 'Content-Type': 'application/zip' },
      body: bytes,
    }),
    'user-token',
    bucket,
    secret,
  )

const read = (path: string, overrides: Record<string, unknown> = {}) =>
  packageFile(
    new Request('https://import.test/internal/import/package-file', {
      method: 'POST',
      body: JSON.stringify({ ...attempt, instanceId, path, ...overrides }),
    }),
    bucket,
  )

it.each(['A', 'B'])(
  'uploads and rechecks %s, including exact files and supported PNG images',
  async (sample) => {
    const bytes = await archive(sample)
    fetcher
      .mockResolvedValueOnce(Response.json(grant))
      .mockImplementationOnce(async (_url, init) => {
        const { artifactRef, sourceKey, expiresAt } = JSON.parse(init.body)
        return Response.json({ artifactRef, sourceKey, expiresAt })
      })
    const response = await upload(bytes)
    expect(response.status).toBe(200)
    const { source, expiresAt } = (await response.json()) as {
      source: { platform: 'archive'; sourceKey: string; artifactRef: string }
      expiresAt: string
    }
    expect(source).toEqual({
      platform: 'archive',
      sourceKey: grant.sourceKey,
      artifactRef: expect.any(String),
    })
    const digest = sha256(new Uint8Array(bytes))
    const proof = createHmac('sha256', secret)
      .update(
        JSON.stringify(['archive', 42, 19, grant.sourceKey, source.artifactRef, digest, expiresAt]),
      )
      .digest('hex')
    expect(fetcher.mock.calls.map(([, init]) => init.redirect)).toEqual(['manual', 'manual'])
    expect(JSON.parse(fetcher.mock.calls[0][1].body)).toEqual({
      communityRef,
      sourceKey: grant.sourceKey,
    })
    expect(fetcher.mock.calls[0][1].headers['X-Groupher-User-Authorization']).toBe(
      'Bearer user-token',
    )
    expect(JSON.parse(fetcher.mock.calls[1][1].body)).toEqual({
      ...grant,
      artifactRef: source.artifactRef,
      digest,
      expiresAt,
      proof,
    })
    expect(fetcher.mock.calls[1][1].headers['X-Groupher-User-Authorization']).toBeUndefined()
    const store = createR2PreviewStore(bucket)
    const dataset = await archiveDataset(bucket, store, instanceId, { ...source, digest })
    const manifest = JSON.parse(file(sample, 'manifest.json').toString())
    expect(dataset.collections).toEqual(manifest.collections)
    expect(dataset.contents).toHaveLength(sample === 'A' ? 1 : 3)
    expect(dataset.assets).toEqual(manifest.assets)
    expect(dataset.diagnostics).toEqual([])
    expect(dataset.nativeManifestDigest).toBe(sha256(file(sample, 'manifest.json')))
    const setup = dataset.contents.find((item) => item.contentKey === 'setup')!
    expect(setup.assetKeys).toEqual(['diagram'])
    expect(await store.getBody(instanceId, setup.bodyRef)).toEqual(
      JSON.parse(file(sample, 'content/setup.json').toString()),
    )
    if (sample === 'B') {
      expect(dataset.contents[0].links).toEqual([
        { sourceCollectionKey: 'cloud', nodeKey: 'intro', contentKey: 'cloud-intro' },
        { contentKey: 'setup' },
      ])
    }
    for (const path of ['manifest.json', 'content/setup.json', 'assets/setup.png']) {
      const raw = await read(path)
      expect(raw.status).toBe(200)
      expect(Buffer.from(await raw.arrayBuffer())).toEqual(file(sample, path))
    }
    expect((await read('../manifest.json')).status).toBe(400)
    expect((await read('content/setup.json', { attempt: 2 })).status).toBe(400)
    expect(
      (
        await read('content/setup.json', {
          attempt: 2,
          instanceId: workflowInstanceId({ ...attempt, attempt: 2 }),
        })
      ).status,
    ).toBe(404)
    expect((await read('private.json')).status).toBe(404)
    await expect(
      archiveDataset(bucket, store, instanceId, { ...source, digest: 'a'.repeat(64) }),
    ).rejects.toThrow('归档摘要不符')
  },
)

it('rejects spoofed identities and unapproved sources without writing bytes', async () => {
  const bytes = await archive('A')
  for (const query of [
    'communityId=42',
    'communityRef=42',
    'communityRef=home',
    'communityRef=cm_' + 'A'.repeat(32),
    'communityRef=' + communityRef + '&actorId=19',
    'communityRef=' + communityRef + '&communityId=42',
  ]) {
    expect((await upload(bytes, query + '&sourceKey=product-manual')).status).toBe(400)
  }
  expect(fetcher).not.toHaveBeenCalled()
  fetcher.mockResolvedValueOnce(
    Response.json({ errorCode: 'import_forbidden', retryable: false }, { status: 403 }),
  )
  expect((await upload(bytes)).status).toBe(403)
  fetcher.mockResolvedValueOnce(Response.json({ ...grant, sourceKey: 'other' }))
  expect((await upload(bytes, 'communityRef=' + communityRef + '&sourceKey=other')).status).toBe(
    400,
  )
  for (const communityId of [0, -1, 1.5, '42']) {
    fetcher.mockResolvedValueOnce(Response.json({ ...grant, communityId }))
    expect((await upload(bytes)).status).toBe(403)
  }
  expect(objects.size).toBe(0)
})

it('preserves frozen Plan bytes and rejects a different digest or revision', async () => {
  const store = createR2PreviewStore(bucket)
  const manifest = '{"schemaVersion":2,"contents":[]}'
  objects.set(
    'import/previews/' + instanceId + '/dataset/manifest.json',
    Uint8Array.from(new TextEncoder().encode(manifest)).buffer,
  )
  const payload = JSON.stringify(
    { jobId, planRevision: 1, plan: {}, datasetDigest: sha256(manifest) },
    null,
    2,
  )
  const result = {
    payload,
    planDigest: sha256(payload),
    datasetRef: 'import/previews/' + instanceId + '/dataset/manifest.json',
  }
  const save = () =>
    savePreview(
      new Request('https://import.test/internal/import/preview', {
        method: 'POST',
        body: JSON.stringify({ jobId, planRevision: 1 }),
      }),
      store,
    )
  fetcher
    .mockResolvedValueOnce(Response.json(result))
    .mockResolvedValueOnce(Response.json(result))
    .mockResolvedValueOnce(Response.json({ ...result, planDigest: 'bad' }))
    .mockResolvedValueOnce(
      Response.json({
        ...result,
        payload: payload.replace('1,', '2,'),
        planDigest: sha256(payload.replace('1,', '2,')),
      }),
    )
  const frozen = await readFrozenPlan(jobId, 1, createR2PreviewStore(bucket))
  expect(frozen.planDigest).toBe(result.planDigest)
  expect((await save()).status).toBe(200)
  expect((await save()).status).toBe(409)
  expect((await save()).status).toBe(409)
  expect(
    Buffer.from(objects.get('import/previews/jobs/' + jobId + '/plans/1.json')!).toString(),
  ).toBe(payload)
})

it('allows only one immutable version across independent Worker stores', async () => {
  const write = (value: string) => createR2PreviewStore(bucket).putReview(jobId, 1, value)
  const results = await Promise.allSettled([write('first'), write('other')])
  expect(results.map((result) => result.status)).toEqual(['fulfilled', 'rejected'])
  await expect(write('first')).resolves.toBeUndefined()
  expect(
    Buffer.from(objects.get('import/previews/jobs/' + jobId + '/plans/1.json')!).toString(),
  ).toBe('first')
})

it('sends original image bytes and verifies the stable reference returned by Phoenix', async () => {
  const unit = { jobId, phase: 'apply', attempt: 1, planRevision: 2, unitId: jobId } as const
  const identity = {
    ...unit,
    instanceId: workflowInstanceId(unit),
    planDigest: 'b'.repeat(64),
    datasetDigest: 'c'.repeat(64),
    contentKey: '安装',
    assetKey: 'diagram',
    targetKey: 'desktop',
  }
  const bytes = file('A', 'assets/setup.png')
  const result = {
    assetKey: 'diagram',
    digest: sha256(bytes),
    sizeBytes: bytes.length,
    assetPublicRef: 'asset_stable',
  }
  fetcher
    .mockResolvedValueOnce(Response.json(result))
    .mockResolvedValueOnce(Response.json({ ...result, assetPublicRef: 'bad' }))
    .mockResolvedValueOnce(Response.json({ ...result, digest: 'bad' }))
  expect(await uploadAsset(identity, Uint8Array.from(bytes).buffer, result.digest)).toEqual(
    result.assetPublicRef,
  )
  const [url, init] = fetcher.mock.calls[0]
  expect(url.pathname).toBe('/internal/import/assets')
  expect(init.redirect).toBe('manual')
  expect(init.headers['Content-Type']).toBe('application/octet-stream')
  expect(JSON.parse(init.headers['x-import-asset'])).toEqual(identity)
  expect(Buffer.from(init.body)).toEqual(bytes)
  await expect(uploadAsset(identity, Uint8Array.from(bytes).buffer, result.digest)).rejects.toThrow(
    'import_proof_invalid',
  )
  await expect(uploadAsset(identity, Uint8Array.from(bytes).buffer, result.digest)).rejects.toThrow(
    'import_proof_invalid',
  )
})

it('preserves an unsupported image diagnostic and refuses even a digest-matching upload', async () => {
  const image = Buffer.from([255, 216, 255, 217])
  const bytes = await archive('A', image)
  const artifactRef = 'import/uploads/' + jobId + '.zip'
  objects.set(artifactRef, bytes)
  const dataset = await archiveDataset(bucket, createR2PreviewStore(bucket), instanceId, {
    platform: 'archive',
    sourceKey: grant.sourceKey,
    artifactRef,
    digest: sha256(new Uint8Array(bytes)),
  })
  expect(dataset.diagnostics).toEqual([
    expect.objectContaining({
      code: 'unsupported_image',
      level: 'error',
      path: 'content/setup.json.1',
    }),
  ])
  const unit = { jobId, phase: 'apply', attempt: 1, planRevision: 1, unitId: jobId } as const
  const identity = {
    ...unit,
    instanceId: workflowInstanceId(unit),
    planDigest: 'b'.repeat(64),
    datasetDigest: 'c'.repeat(64),
    contentKey: 'setup',
    targetKey: 'docs',
    assetKey: 'diagram',
  }
  await expect(uploadAsset(identity, Uint8Array.from(image).buffer, sha256(image))).rejects.toThrow(
    'import_input_invalid',
  )
  expect(fetcher).not.toHaveBeenCalled()
})

it.each(['authorized', 'denied', 'changed'])(
  'runs the frozen PNG unit with %s Phoenix receipt',
  async (mode) => {
    const bytes = await archive('A')
    const artifactRef = 'import/uploads/' + jobId + '.zip'
    objects.set(artifactRef, bytes)
    const store = createR2PreviewStore(bucket)
    const dataset = await archiveDataset(bucket, store, instanceId, {
      platform: 'archive',
      sourceKey: grant.sourceKey,
      artifactRef,
      digest: sha256(new Uint8Array(bytes)),
    })
    expect(dataset.diagnostics).toEqual([])
    const { datasetDigest } = await store.putManifest(instanceId, dataset)
    const unit = { jobId, phase: 'apply', attempt: 1, planRevision: 1, unitId: jobId } as const
    const event = { payload: unit, instanceId: workflowInstanceId(unit) } as WorkflowEvent<Dispatch>
    const step = {
      do: async (_name: string, action: () => Promise<unknown>) => action(),
    } as WorkflowStep
    const payload = JSON.stringify({
      jobId,
      planRevision: 1,
      datasetDigest,
      plan: {
        conflicts: [],
        units: [{ unitId: jobId, targetKeys: ['docs'] }],
        operations: [
          {
            targetKey: 'docs',
            contentKey: 'setup',
            contentDecision: 'create',
            decision: 'useSource',
          },
        ],
      },
    })
    const frozen = {
      payload,
      planDigest: sha256(payload),
      datasetRef: 'import/previews/' + instanceId + '/dataset/manifest.json',
    }
    const claim = {
      claimed: true,
      expiresAt: '2099-01-01T00:00:00Z',
      datasetDigest,
      ...frozen,
      references: {
        setup: { links: [], assets: mode === 'changed' ? { diagram: 'asset_previous' } : {} },
      },
    }
    const execution = {
      ...unit,
      instanceId: event.instanceId,
      planDigest: frozen.planDigest,
      datasetDigest,
    }
    const progress = (pending: number) => ({
      ...unit,
      counts: { pending, total: 1, ready: 1 - pending, skipped: 0, failed: 0 },
    })
    const original = file('A', 'assets/setup.png')
    const receipt = {
      assetKey: 'diagram',
      sizeBytes: original.length,
      digest: sha256(original),
      assetPublicRef: 'asset_stable',
    }
    fetcher
      .mockResolvedValueOnce(Response.json(claim))
      .mockResolvedValueOnce(Response.json(frozen))
      .mockResolvedValueOnce(Response.json({ ...progress(1), pendingKeys: ['setup'] }))
      .mockResolvedValueOnce(
        mode === 'denied'
          ? Response.json({ errorCode: 'import_forbidden', retryable: false }, { status: 403 })
          : Response.json(receipt),
      )
      .mockResolvedValueOnce(Response.json({ ...progress(0), staged: ['setup'], replayed: [] }))
      .mockResolvedValueOnce(Response.json(unit))
    const run = runImportApply(event, step, bucket)
    if (mode === 'authorized') await run
    else
      await expect(run).rejects.toThrow(
        mode === 'denied' ? 'import_forbidden' : 'import_intent_conflict',
      )
    const paths = fetcher.mock.calls.map(([url]) => url.pathname.split('/').pop())
    expect(paths.slice(0, 4)).toEqual(['claim', 'plan', 'resume', 'assets'])
    const request = fetcher.mock.calls[3][1]
    expect(request.headers.Authorization).toBe('Bearer service-token')
    expect(JSON.parse(request.headers['x-import-asset'])).toEqual({
      ...execution,
      targetKey: 'docs',
      contentKey: 'setup',
      assetKey: 'diagram',
    })
    expect(Buffer.from(request.body)).toEqual(original)
    if (mode !== 'authorized') {
      expect(paths).not.toContain('stage')
      expect(paths).not.toContain('apply')
      return
    }
    expect(paths).toEqual(['claim', 'plan', 'resume', 'assets', 'stage', 'apply'])
    const stage = JSON.parse(fetcher.mock.calls[4][1].body)
    expect(stage).toMatchObject(execution)
    const { bodyBag } = stage.items[0]
    const sourceBody = JSON.parse(file('A', 'content/setup.json').toString())
    expect(JSON.parse(bodyBag.json)).toEqual([
      sourceBody[0],
      { type: 'img', assetPublicRef: receipt.assetPublicRef, children: [{ text: '' }] },
    ])
    expect(bodyBag.html).toContain('<img data-asset-public-ref="asset_stable" alt="" />')
    expect(bodyBag.html).not.toContain('src=')
    expect(bodyBag.json).not.toContain('assetKey')
    expect(JSON.parse(fetcher.mock.calls[5][1].body)).toEqual(execution)
  },
)

it.each(['delegation', 'authorize', 'register'])(
  'bounds a stalled 503 body in %s and emits safe correlated events',
  async (phase) => {
    const bytes = await archive('A')
    vi.useFakeTimers()
    const info = vi.spyOn(console, 'info').mockImplementation(() => {})
    const warn = vi.spyOn(console, 'warn').mockImplementation(() => {})
    const stalled = new Response(new ReadableStream({ start() {} }), {
      status: 503,
      headers: { 'content-length': '100', 'content-encoding': 'gzip' },
    })
    if (phase === 'register') fetcher.mockResolvedValueOnce(Response.json(grant))
    fetcher.mockResolvedValueOnce(stalled)
    const app = createApp({
      serviceTokenVerifier: {
        verify: async () => ({
          audience: 'import:internal-api',
          subject: 'service:workspace',
          tokenId: 'private-token',
          scopes: new Set(['docs:import:proxy']),
        }),
      },
      ...(phase !== 'delegation' && {
        resolveDelegationSubject: async () => 'user:private-identity',
      }),
      handlers: {
        uploadArchive: (request, token, trace) =>
          uploadArchive(request, token, bucket, secret, trace),
      },
    })
    const response = app.request(
      '/api/docs/import/archives?communityRef=' + communityRef + '&sourceKey=product-manual',
      {
        method: 'POST',
        body: bytes,
        headers: {
          Authorization: 'Bearer private-service',
          'X-Groupher-User-Authorization': 'Bearer private-user',
          'content-type': 'application/zip',
        },
      },
    )
    await vi.advanceTimersByTimeAsync(0)
    const started = info.mock.calls.map(([value]) => value)
    expect(started).toContainEqual(
      expect.objectContaining({ phase, outcome: 'headers', status: 503 }),
    )
    await vi.advanceTimersByTimeAsync(15_000)
    const result = await response
    expect(result.status).toBe(phase === 'delegation' ? 401 : 503)
    expect(await result.json()).toEqual(
      phase === 'delegation'
        ? { errorCode: 'import_service_principal_invalid', retryable: false }
        : { errorCode: 'import_dispatch_unavailable', retryable: true },
    )
    for (const name of ['content-length', 'content-encoding', 'transfer-encoding'])
      expect(result.headers.has(name)).toBe(false)
    const events = [...started, ...warn.mock.calls.map(([value]) => value)]
    expect(events).toContainEqual(
      expect.objectContaining({ phase, outcome: 'timeout', elapsedMs: 15_000 }),
    )
    expect(new Set(events.map((item) => item.requestId)).size).toBe(1)
    expect(JSON.stringify(events)).not.toMatch(
      /private-|product-manual|cm_|https?:|service-token|Bearer|setup.png/,
    )
    expect(fetcher).toHaveBeenCalledTimes(phase === 'register' ? 2 : 1)
  },
)

it('bounds an incomplete request body and stops before storage or registration', async () => {
  vi.useFakeTimers()
  const warn = vi.spyOn(console, 'warn').mockImplementation(() => {})
  const cancel = vi.fn()
  fetcher.mockResolvedValueOnce(Response.json(grant))
  const response = uploadArchive(
    new Request(
      'https://import.test/api/docs/import/archives?communityRef=' +
        communityRef +
        '&sourceKey=product-manual',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/zip' },
        body: new ReadableStream({ cancel }),
        duplex: 'half',
      } as RequestInit,
    ),
    'private-token',
    bucket,
    secret,
  )
  await vi.advanceTimersByTimeAsync(15_000)
  expect((await response).status).toBe(503)
  expect(cancel).toHaveBeenCalledOnce()
  expect(warn).toHaveBeenCalledWith(
    expect.objectContaining({ phase: 'read_validate', outcome: 'timeout' }),
  )
  expect(objects.size).toBe(0)
  expect(fetcher).toHaveBeenCalledOnce()
})

it('bounds stalled R2 writes without registering the archive or logging raw errors', async () => {
  const bytes = await archive('A')
  vi.useFakeTimers()
  const warn = vi.spyOn(console, 'warn').mockImplementation(() => {})
  vi.spyOn(bucket, 'put').mockImplementationOnce(() => new Promise(() => {}))
  fetcher.mockResolvedValueOnce(Response.json(grant))
  const response = upload(bytes)
  await vi.advanceTimersByTimeAsync(15_000)
  expect((await response).status).toBe(503)
  expect(warn).toHaveBeenCalledWith(expect.objectContaining({ phase: 'r2', outcome: 'timeout' }))
  expect(fetcher).toHaveBeenCalledOnce()
})

it('refuses a redirect in archive authorization without transmitting the ZIP or exposing the location', async () => {
  const warn = vi.spyOn(console, 'warn').mockImplementation(() => {})
  const bytes = await archive('A')
  fetcher.mockResolvedValueOnce(
    new Response(null, {
      status: 307,
      headers: { location: 'https://other.example.test/private' },
    }),
  )
  const result = await upload(bytes)
  expect(result.status).toBe(503)
  expect(await result.json()).toEqual({ errorCode: 'import_dispatch_unavailable', retryable: true })
  expect(fetcher).toHaveBeenCalledOnce()
  expect(fetcher.mock.calls[0][1].redirect).toBe('manual')
  expect(objects.size).toBe(0)
  expect(warn).toHaveBeenCalledWith(
    expect.objectContaining({ phase: 'authorize', outcome: 'redirect', status: 307 }),
  )
  expect(JSON.stringify(warn.mock.calls)).not.toContain('other.example.test')
})
