import { createHash, createHmac } from 'node:crypto'
import { readFileSync } from 'node:fs'
import { crc32, deflateSync, gzipSync } from 'node:zlib'

import tar from 'tar-stream'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'

import { workflowInstanceId, type Dispatch } from './lib/import/core/workflowInstance'
import { publishSource } from './lib/import/threads/docs/publisher'
import { rebuildReferences } from './lib/import/threads/docs/rebuildReferences'

vi.mock('cloudflare:workers', () => ({ WorkflowEntrypoint: class {} }))
vi.mock('cloudflare:workflows', () => ({ NonRetryableError: class extends Error {} }))
vi.mock('@groupher/service/auth', () => ({
  createServiceAuthClientFromEnv: () => ({ getToken: async () => 'service-token' }),
}))
vi.mock('./app', () => ({ createApp: vi.fn() }))

const jobId = 'd4ad6ae9-7c8c-43e6-8962-c9e6cb0ab79c'
const analysis = { jobId, phase: 'analyze', attempt: 1 } as const
const unit = { jobId, phase: 'apply', attempt: 2, planRevision: 3, unitId: jobId } as const
const claim = {
  claimed: true,
  source: { platform: 'github', repo: 'acme/docs', branch: 'release/next', contentRoot: 'docs' },
  expiresAt: '2030-01-01T00:00:00Z',
}
const receipt = {
  manifest: '{}',
  datasetRef: 'import/previews/' + workflowInstanceId(analysis) + '/dataset/manifest.json',
  datasetDigest: 'a'.repeat(64),
  sourceRevision: 'b'.repeat(40),
}
const secret = 'test-completion-secret'
const fetcher = vi.fn()
const analyze = vi.fn()
const apply = vi.hoisted(() => vi.fn())
vi.mock('../workers/importApply', () => ({ runImportApply: apply }))

beforeEach(() => {
  vi.stubEnv('PHOENIX_GRAPHQL_ENDPOINT', 'https://api.test/graphql')
  vi.stubGlobal('fetch', fetcher)
  analyze.mockResolvedValue(receipt)
})

afterEach(() => {
  vi.unstubAllGlobals()
  vi.unstubAllEnvs()
})

const run = async (
  payload: Dispatch,
  instanceId = workflowInstanceId(payload),
  artifacts?: unknown,
  restoredStep?: { do: (name: string, ...args: unknown[]) => Promise<unknown> },
) => {
  const entrypoint = '../cf-worker'
  const { ImportWorkflow, ApplyWorkflow } = await import(entrypoint)
  const workflow = payload.phase === 'apply' ? ApplyWorkflow : ImportWorkflow
  const step = {
    do: async (_name: string, ...args: unknown[]) => {
      const action = args.at(-1) as () => Promise<void>
      try {
        return await action()
      } catch (error) {
        if (error instanceof TypeError) return action()
        throw error
      }
    },
  }
  return Reflect.apply(
    workflow.prototype.run,
    {
      env: { IMPORT_COMPLETION_SECRET: secret, ARTIFACTS: artifacts ?? {} },
      ...(artifacts ? { analyze: ImportWorkflow.prototype.analyze } : { analyze }),
    },
    [{ payload, instanceId }, restoredStep ?? step],
  ) as Promise<void>
}

const requests = () =>
  fetcher.mock.calls.map(([url, init]) => ({
    path: url.pathname,
    body: JSON.parse(init.body),
    authorization: init.headers.Authorization,
  }))

it('recovers lost claim and completion responses using the same instance and receipt', async () => {
  fetcher
    .mockRejectedValueOnce(new TypeError('lost claim'))
    .mockResolvedValueOnce(Response.json(claim))
    .mockRejectedValueOnce(new TypeError('lost completion'))
    .mockResolvedValueOnce(Response.json({ status: 'reviewing' }))
  await run(analysis)
  const instanceId = workflowInstanceId(analysis)
  const attempt = { ...analysis, instanceId }
  const proof = createHmac('sha256', secret)
    .update(
      JSON.stringify([
        instanceId,
        receipt.datasetRef,
        receipt.datasetDigest,
        receipt.sourceRevision,
      ]),
    )
    .digest('hex')
  const claimRequest = {
    path: '/internal/import/claim',
    body: attempt,
    authorization: 'Bearer service-token',
  }
  const completeRequest = {
    ...claimRequest,
    path: '/internal/import/complete',
    body: { ...attempt, ...receipt, completionProof: proof },
  }
  expect(requests()).toEqual([claimRequest, claimRequest, completeRequest, completeRequest])
  expect(analyze).toHaveBeenCalledExactlyOnceWith(claim.source, instanceId, expect.anything())
})

it.each([300, 301, 302, 303, 304, 307, 308, 399])(
  'rejects Phoenix redirect %i before reading any claim',
  async (status) => {
    const info = vi.spyOn(console, 'info').mockImplementation(() => {})
    const warn = vi.spyOn(console, 'warn').mockImplementation(() => {})
    const upstream = new Response(status === 304 ? null : JSON.stringify(claim), {
      status,
      headers: { location: 'https://other.example.test' },
    })
    const read = vi.spyOn(upstream, 'json')
    fetcher.mockResolvedValueOnce(upstream)
    await expect(run(analysis)).rejects.toThrow('import_dispatch_unavailable')
    expect(fetcher).toHaveBeenCalledOnce()
    expect(fetcher.mock.calls[0][1].redirect).toBe('manual')
    expect(read).not.toHaveBeenCalled()
    expect(analyze).not.toHaveBeenCalled()
    expect(info).toHaveBeenCalledWith(
      expect.objectContaining({
        event: 'import_claim',
        phase: 'claim',
        outcome: 'headers',
        status,
      }),
    )
    expect(warn).toHaveBeenCalledWith(
      expect.objectContaining({ event: 'import_claim', outcome: 'redirect', status }),
    )
    expect(JSON.stringify([...info.mock.calls, ...warn.mock.calls])).not.toContain(
      'other.example.test',
    )
  },
)

it.each(['import_attempt_stale', 'import_attempt_unknown', 'import_forbidden'])(
  'stops before work on %s without sending a failure callback',
  async (errorCode) => {
    fetcher.mockResolvedValueOnce(Response.json({ errorCode, retryable: false }, { status: 409 }))
    await expect(run(analysis)).rejects.toThrow(errorCode)
    expect(analyze).not.toHaveBeenCalled()
    expect(fetcher).toHaveBeenCalledOnce()
  },
)

it('rejects an unrelated instance before any callback', async () => {
  await expect(run(analysis, workflowInstanceId(unit))).rejects.toThrow('import_input_invalid')
  expect(fetcher).not.toHaveBeenCalled()
})

it('forwards the complete unit event to the Apply Workflow exactly once', async () => {
  await run(unit)
  expect(apply).toHaveBeenCalledExactlyOnceWith(
    { payload: unit, instanceId: workflowInstanceId(unit) },
    expect.anything(),
    {},
  )
  expect(analyze).not.toHaveBeenCalled()
})

it('reports a failed analysis without leaking raw error text', async () => {
  fetcher
    .mockResolvedValueOnce(Response.json(claim))
    .mockResolvedValueOnce(Response.json({ status: 'failed' }))
  analyze.mockRejectedValueOnce(new Error('private source detail'))
  await expect(run(analysis)).rejects.toThrow('private source detail')
  expect(requests()[1].body).toEqual({
    ...analysis,
    instanceId: workflowInstanceId(analysis),
    errorCode: 'doc_import_workflow_failed',
    retryable: true,
  })
})

it('does not report failure after an authorization change at completion', async () => {
  fetcher
    .mockResolvedValueOnce(Response.json(claim))
    .mockResolvedValueOnce(
      Response.json({ errorCode: 'import_forbidden', retryable: false }, { status: 403 }),
    )
  await expect(run(analysis)).rejects.toThrow('import_forbidden')
  expect(requests().map((request) => request.path)).toEqual([
    '/internal/import/claim',
    '/internal/import/complete',
  ])
})

const runArchive = async (pack: ReturnType<typeof tar.pack>, interrupt = false) => {
  pack.finalize()
  const parts: Buffer[] = []
  for await (const chunk of pack) parts.push(Buffer.from(chunk as Uint8Array))
  const archive = gzipSync(Buffer.concat(parts))
  const objects = new Map<string, ArrayBuffer>()
  const bucket = {
    createMultipartUpload: async (key: string) => ({
      uploadPart: async (_number: number, bytes: Uint8Array) => {
        objects.set(key, Uint8Array.from(bytes).buffer)
        return { etag: 'part-1', partNumber: 1 }
      },
      complete: async () => undefined,
    }),
    head: async (key: string) => (objects.has(key) ? { key } : null),
    get: async (key: string) => {
      const bytes = objects.get(key)
      return bytes ? new Response(bytes) : null
    },
    put: async (key: string, data: BodyInit) => {
      objects.set(key, await new Response(data).arrayBuffer())
      return { key, etag: 'stored' }
    },
  }
  vi.stubGlobal(
    'FixedLengthStream',
    class extends TransformStream {
      constructor() {
        super()
      }
    },
  )
  fetcher
    .mockResolvedValueOnce(Response.json(claim))
    .mockResolvedValueOnce(Response.json({ sha: receipt.sourceRevision }))
    .mockResolvedValueOnce(new Response(archive))
    .mockResolvedValueOnce(Response.json({ status: 'reviewing' }))
  const instanceId = workflowInstanceId(analysis)
  if (!interrupt) {
    await run(analysis, instanceId, bucket)
    return objects
  }

  // 模拟进程退出后只保留已提交的步骤回执和 R2 对象。每轮重新创建执行上下文。
  const put = vi.spyOn(bucket, 'put')
  const multipart = vi.spyOn(bucket, 'createMultipartUpload')
  let journal = '{}'
  const restart = (stopBeforeCompletion: boolean) => {
    const saved: Record<string, unknown> = JSON.parse(journal)
    return run(analysis, instanceId, bucket, {
      do: async (name, ...args) => {
        if (Object.hasOwn(saved, name)) return saved[name]
        if (stopBeforeCompletion && name === 'complete import attempt') {
          throw new Error('interrupted before completion')
        }
        const action = args.at(-1) as () => Promise<unknown>
        const value = await action()
        saved[name] = value ?? null
        journal = JSON.stringify(saved)
        return value
      },
    })
  }

  await expect(restart(true)).rejects.toThrow('interrupted before completion')
  expect(fetcher).toHaveBeenCalledTimes(3)
  expect(objects.has(receipt.datasetRef)).toBe(true)
  const writes = [put.mock.calls.length, multipart.mock.calls.length]
  expect(writes[0]).toBeGreaterThan(0)
  expect(writes[1]).toBeGreaterThan(0)
  await restart(false)
  await restart(false)
  expect([put.mock.calls.length, multipart.mock.calls.length]).toEqual(writes)
  expect(fetcher).toHaveBeenCalledTimes(4)
  expect(fetcher.mock.calls.map(([url]) => url.pathname)).toEqual([
    '/internal/import/claim',
    '/repos/acme/docs/commits/release%2Fnext',
    '/acme/docs/tar.gz/' + receipt.sourceRevision,
    '/internal/import/complete',
  ])
  const completion = JSON.parse(fetcher.mock.calls[3][1].body)
  const bytes = Buffer.from(objects.get(receipt.datasetRef)!)
  expect(completion).toMatchObject({
    ...analysis,
    instanceId,
    datasetRef: receipt.datasetRef,
    datasetDigest: createHash('sha256').update(bytes).digest('hex'),
    manifest: bytes.toString(),
  })
  return objects
}

const vitepressFiles = [
  'docs/.vitepress/config.ts',
  'docs/guide/index.md',
  'docs/guide/installation.md',
  'docs/reference/configuration.md',
]

const vitepressArchive = () => {
  const pack = tar.pack()
  for (const file of vitepressFiles) {
    const bytes = readFileSync(
      new URL('../test/fixtures/frameworks/vitepress/basic/' + file, import.meta.url),
    )
    pack.entry({ name: 'docs-revision/' + file }, bytes)
  }
  return pack
}

it('同一实例中断后从已保存的步骤回执继续，完成后重放不重复写入', async () => {
  await runArchive(vitepressArchive(), true)
})

it('pins the claimed branch and publishes the digest of the actual VitePress manifest', async () => {
  const objects = await runArchive(vitepressArchive())
  expect(fetcher.mock.calls[1][0]).toEqual(
    new URL('https://api.github.com/repos/acme/docs/commits/release%2Fnext'),
  )
  expect(fetcher.mock.calls[2][0]).toEqual(
    new URL('https://codeload.github.com/acme/docs/tar.gz/' + receipt.sourceRevision),
  )
  const completion = JSON.parse(fetcher.mock.calls[3][1].body)
  const bytes = Buffer.from(objects.get(receipt.datasetRef)!)
  expect(completion.datasetRef).toBe(receipt.datasetRef)
  expect(completion.datasetDigest).toBe(createHash('sha256').update(bytes).digest('hex'))
  const manifest = JSON.parse(bytes.toString())
  expect(completion.manifest).toBe(bytes.toString())
  expect(manifest.source).toEqual({ ...claim.source, revision: receipt.sourceRevision })
  expect(manifest.schemaVersion).toBe(2)
  expect(manifest.contents.map((doc: { contentKey: string }) => doc.contentKey)).toEqual(
    vitepressFiles.slice(1),
  )
  expect(
    manifest.contents.every((doc: { identity: string }) => doc.identity === 'unresolved'),
  ).toBe(true)
})

it('extracts 248 Markdown files, selects 206 pages and keeps larger source and config text', async () => {
  const pack = tar.pack()
  const nav = ['nav:']
  for (let index = 0; index < 248; index++) {
    const file = 'page-' + index + '.md'
    if (index < 206) nav.push('  - Page ' + index + ': ' + file)
    const body = '# Page ' + index + '\n\n' + (index === 0 ? 'a'.repeat(17 * 1024) : 'Text')
    pack.entry({ name: 'repo/docs/' + file }, body)
  }
  pack.entry({ name: 'repo/mkdocs.yml' }, nav.join('\n') + '\n# ' + 'a'.repeat(17 * 1024))
  pack.entry({ name: 'repo/other/large.md' }, 'x'.repeat(2 * 1024 * 1024 + 1))
  pack.entry({ name: 'repo/docs/link.md', type: 'symlink', linkname: 'page-0.md' })
  for (let index = 0; index < 4749; index++) {
    pack.entry({ name: 'repo/images/' + index + '.png' }, 'x')
  }
  const objects = await runArchive(pack)
  const manifest = JSON.parse(Buffer.from(objects.get(receipt.datasetRef)!).toString())
  expect(manifest.contents).toHaveLength(206)
  expect(
    manifest.diagnostics.filter((item: { code: string }) => item.code === 'excluded_source'),
  ).toHaveLength(42)
  expect([...objects.keys()].filter((key) => key.includes('/source/'))).toHaveLength(249)
  const first = manifest.contents[0]
  const body = objects.get(receipt.datasetRef.replace('manifest.json', first.bodyRef))!
  expect(body.byteLength).toBeGreaterThan(16 * 1024)
})

it.each([
  ['archive_file_limit_exceeded', 5001, 'image.png', 'x'],
  ['archive_document_limit_exceeded', 1, 'docs/page.md', 'x'.repeat(2 * 1024 * 1024 + 1)],
  ['archive_single_file_limit', 1, 'raw.bin', 'x'.repeat(10 * 1024 * 1024 + 1)],
  ['archive_path_limit_exceeded', 1, 'docs/' + 'a'.repeat(509) + '.md', 'x'],
  ['unsafe_archive_entry', 1, 'docs/../escape.md', 'x'],
] as const)('rejects %s before publishing the Dataset', async (error, count, path, body) => {
  const pack = tar.pack()
  for (let index = 0; index < count; index++) {
    pack.entry({ name: 'repo/' + (count > 1 ? index + '-' : '') + path }, body)
  }
  await expect(runArchive(pack)).rejects.toThrow(error)
  const [url, init] = fetcher.mock.calls.at(-1)!
  expect(url.pathname).toBe('/internal/import/fail')
  expect(JSON.parse(init.body)).toMatchObject({ retryable: false })
})

const sourceImage = () =>
  readFileSync(new URL('../../../docs/import/m3-0/a/A/assets/setup.png', import.meta.url))

const analyzeMarkdown = async (body: string, png = sourceImage()) => {
  const pack = tar.pack()
  pack.entry({ name: 'repo/mkdocs.yml' }, 'nav:\n  - Home: index.md')
  pack.entry({ name: 'repo/docs/index.md' }, body)
  pack.entry({ name: 'repo/docs/images/setup.png' }, png)
  pack.entry({ name: 'repo/private/setup.png' }, png)
  pack.entry({ name: 'repo/docs/images/link.png', type: 'symlink', linkname: 'setup.png' })
  const objects = await runArchive(pack)
  const manifest = JSON.parse(Buffer.from(objects.get(receipt.datasetRef)!).toString())
  const content = manifest.contents[0]
  const root = receipt.datasetRef.replace('manifest.json', '')
  const saved = JSON.parse(Buffer.from(objects.get(root + content.bodyRef)!).toString())
  return { manifest, content, objects, root, saved }
}

it('keeps verified in-root PNG bytes and image positions, with stable per-body references', async () => {
  const source = '# Home\n\nFirst\n\n![](images/setup.png)\n\nSecond\n\n![](./images/setup.png)'
  const { manifest, content, objects, root, saved } = await analyzeMarkdown(source)
  expect(manifest.diagnostics.filter((item: { level: string }) => item.level === 'error')).toEqual(
    [],
  )
  expect(manifest.assets).toHaveLength(1)
  const asset = manifest.assets[0]
  expect(asset.digest).toBe(createHash('sha256').update(sourceImage()).digest('hex'))
  expect(content.assetKeys).toEqual([asset.assetKey])
  expect(Buffer.from(objects.get(root + 'package/' + asset.path)!)).toEqual(sourceImage())
  expect(saved.map((node: { type: string }) => node.type)).toEqual(['p', 'img', 'p', 'img'])
  expect(saved[1]).toMatchObject({ assetKey: asset.assetKey, children: [{ text: '' }] })
  expect(saved[3]).toEqual(saved[1])
  const body = rebuildReferences(saved, {
    links: [],
    assets: { [asset.assetKey]: 'asset_imported' },
  })
  const result = await publishSource(content.contentKey, body)
  expect(result).toHaveProperty('bodyBag')
  if ('bodyBag' in result) {
    expect(result.bodyBag.html.match(/data-asset-public-ref="asset_imported"/g)).toHaveLength(2)
    expect(result.bodyBag.html).not.toContain('src=')
    expect(result.bodyBag.json).not.toContain('assetKey')
  }
  expect(fetcher).toHaveBeenCalledTimes(4)
  expect([...objects.keys()].some((key) => key.includes('private/setup.png'))).toBe(false)
})

it('changes the semantic digest when only the image bytes change at the same source path', async () => {
  const source = '# Home\n\n![](images/setup.png)'
  const first = await analyzeMarkdown(source)
  const original = sourceImage()
  const pixels = deflateSync(Buffer.from([0, 0, 255]))
  const chunk = Buffer.concat([Buffer.from('IDAT'), pixels])
  const framing = Buffer.alloc(8)
  framing.writeUInt32BE(pixels.length)
  framing.writeUInt32BE(crc32(chunk), 4)
  const changed = Buffer.concat([
    original.subarray(0, 33),
    framing.subarray(0, 4),
    chunk,
    framing.subarray(4),
    original.subarray(-12),
  ])
  const second = await analyzeMarkdown(source, changed)
  expect(first.content.sourceDigest).toBe(second.content.sourceDigest)
  expect(first.content.normalizedContentDigest).not.toBe(second.content.normalizedContentDigest)
})

it.each([
  '![](https://cdn.example.org/pic.png?token=private-token)',
  '![](../private/setup.png)',
  '![](images/link.png)',
  '![](images/missing.png)',
  '![](images/setup.png?token=private-token)',
  'Inline ![](images/setup.png)',
  '![](images/setup.png#part)',
  '[Home](./index.md?token=private-token#top)',
])(
  'blocks unsupported source references without disclosing parameters or fetching %s',
  async (reference) => {
    const { manifest, content } = await analyzeMarkdown('# Home\n\n' + reference)
    expect(manifest.diagnostics).toContainEqual(
      expect.objectContaining({ level: 'error', sourceRef: 'docs/index.md' }),
    )
    expect(JSON.stringify(manifest.diagnostics)).not.toContain('private-token')
    expect(manifest.assets).toEqual([])
    expect(content.assetKeys).toEqual([])
    expect(fetcher).toHaveBeenCalledTimes(4)
  },
)

it('retains a corrupted local PNG diagnostic before any asset is authorized', async () => {
  const { manifest } = await analyzeMarkdown('# Home\n\n![](images/setup.png)', Buffer.from('bad'))
  expect(manifest.diagnostics).toContainEqual(
    expect.objectContaining({ level: 'error', sourceRef: 'docs/index.md' }),
  )
  expect(manifest.assets).toEqual([])
})

it('does not start analysis if a cached claim is already expired', async () => {
  fetcher.mockResolvedValueOnce(Response.json({ ...claim, expiresAt: '2020-01-01T00:00:00Z' }))
  await expect(run(analysis)).rejects.toThrow('import_attempt_stale')
  expect(analyze).not.toHaveBeenCalled()
  expect(fetcher).toHaveBeenCalledOnce()
})
