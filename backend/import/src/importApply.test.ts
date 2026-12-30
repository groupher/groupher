import type { R2Bucket } from '@cloudflare/workers-types'
import { canonicalizeValue } from '@groupher/rich-editor/node'
import type { WorkflowEvent, WorkflowStep } from 'cloudflare:workers'
import { beforeEach, expect, it, vi } from 'vitest'

import { runImportApply } from '../workers/importApply'
import { sha256 } from './lib/import/core/preview-store/previewStore'
import { workflowInstanceId, type Dispatch } from './lib/import/core/workflowInstance'
import * as publisher from './lib/import/threads/docs/publisher'
import * as references from './lib/import/threads/docs/rebuildReferences'
import { CallbackError, postImport, uploadAsset } from './lib/import/transport/phoenix/attempt'

vi.mock('cloudflare:workflows', () => ({ NonRetryableError: class extends Error {} }))
vi.mock('@groupher/service/auth', () => ({
  createServiceAuthClientFromEnv: () => ({ getToken: async () => 'token' }),
}))
vi.mock('./lib/import/core/preview-store/cloudflare', () => ({
  createR2PreviewStore: () => store,
}))
vi.mock('./lib/import/transport/phoenix/attempt', async (original) => {
  const transport = await original<typeof import('./lib/import/transport/phoenix/attempt')>()
  return {
    ...transport,
    postImport: vi.fn(),
    uploadAsset: vi.fn(),
    failAttempt: (attempt: object, errorCode: string, retryable: boolean) =>
      postImport('fail', { ...attempt, errorCode, retryable }),
  }
})

const unit = {
  jobId: 'd4ad6ae9-7c8c-43e6-8962-c9e6cb0ab79c',
  phase: 'apply',
  attempt: 2,
  planRevision: 3,
  unitId: 'd4ad6ae9-7c8c-43e6-8962-c9e6cb0ab79d',
} as const
const event = { payload: unit, instanceId: workflowInstanceId(unit) } as WorkflowEvent<Dispatch>
const analysis = 'import-' + unit.jobId + '-analyze-1'
const datasetRef = 'import/previews/' + analysis + '/dataset/manifest.json'
const store = {
  getManifest: vi.fn(),
  getBody: vi.fn(),
  putReview: vi.fn(),
}
const bucket = { get: vi.fn() }
const step = {
  do: async (_name: string, action: () => Promise<unknown>) => action(),
} as WorkflowStep
const run = () => runImportApply(event, step, bucket as unknown as R2Bucket)
const transport = vi.mocked(postImport)
const body = [{ type: 'p', children: [{ text: 'hello' }] }]
const sourceDigest = 'a'.repeat(64)
const content = (key: string) => ({
  contentKey: key,
  bodyRef: 'bodies/' + sha256(key) + '.json',
  sourceDigest,
  normalizedContentDigest: sha256(JSON.stringify(canonicalizeValue(body))),
  assetKeys: [] as string[],
  links: [] as unknown[],
})
const operation = (key: string) => ({
  targetKey: 'docs',
  contentKey: key,
  contentDecision: 'create',
  decision: 'useSource',
})
const setup = (
  keys: string[],
  pending = keys,
  refs?: object,
  images = false,
  linkedBody?: unknown[],
) => {
  const contents = keys.map(content)
  if (linkedBody) {
    contents[0].normalizedContentDigest = sha256(JSON.stringify(canonicalizeValue(linkedBody)))
    contents[0].links = [{ contentKey: 'a' }]
  }
  const image = { type: 'img', assetKey: 'diagram', children: [{ text: '' }] }
  const bytes = new Uint8Array([1, 2, 3])
  const asset = { assetKey: 'diagram', path: 'images/diagram.png', digest: sha256(bytes) }
  const manifest = JSON.stringify({
    schemaVersion: 2,
    codecVersion: 'plate-v1',
    contents: images
      ? [
          {
            ...contents[0],
            assetKeys: ['diagram'],
            normalizedContentDigest: sha256(
              JSON.stringify([{ assetKey: 'diagram', children: [{ text: '' }], type: 'img' }]),
            ),
          },
        ]
      : contents,
    assets: images ? [asset] : [],
  })
  const datasetDigest = sha256(manifest)
  const payload = JSON.stringify({
    jobId: unit.jobId,
    planRevision: unit.planRevision,
    datasetDigest,
    plan: {
      conflicts: [],
      units: [{ unitId: unit.unitId, targetKeys: ['docs'] }],
      operations: [...keys.map(operation), { ...operation('ignored'), decision: 'skip' }],
    },
  })
  const planDigest = sha256(payload)
  const execution = { ...unit, instanceId: event.instanceId, planDigest, datasetDigest }
  const claim = {
    claimed: true,
    expiresAt: '2099-01-01T00:00:00Z',
    datasetRef,
    planDigest,
    datasetDigest,
    references: refs,
  }
  const counts = (remaining: number, failed = 0) => ({
    total: keys.length,
    pending: remaining,
    ready: keys.length - remaining - failed,
    skipped: 0,
    failed,
  })
  let remaining = pending.length
  store.getManifest.mockResolvedValue(manifest)
  store.getBody.mockResolvedValue(images ? [image] : (linkedBody ?? body))
  bucket.get.mockResolvedValue({ size: bytes.length, arrayBuffer: async () => bytes.buffer })
  vi.mocked(uploadAsset).mockResolvedValue('asset_authorized')
  transport.mockImplementation(async (path, input) => {
    if (path === 'claim') return claim
    if (path === 'plan') return { payload, planDigest, datasetRef }
    if (path === 'resume') return { ...unit, counts: counts(remaining), pendingKeys: pending }
    if (path === 'stage') {
      const items = input.items as Array<{ contentKey: string; failed?: unknown }>
      remaining -= items.length
      return {
        ...unit,
        counts: counts(remaining, items.filter((item) => item.failed).length),
        staged: items.map((item) => item.contentKey),
        replayed: [],
      }
    }
    if (path === 'apply') return { ...unit, commandId: unit.jobId, collections: {}, articles: {} }
    return {}
  })
  return { execution, claim, asset, bytes }
}
const calls = (path: string) =>
  transport.mock.calls.filter(([name]) => name === path).map(([, value]) => value)

beforeEach(() => {
  vi.resetAllMocks()
})

it('只处理当前单元缺失正文，按四条分批并提交八项身份', async () => {
  const pending = ['b', 'c', 'd', 'e', 'f']
  const { execution } = setup(['a', ...pending], pending)
  await run()
  expect(calls('resume')).toEqual([execution])
  expect(calls('apply')).toEqual([execution])
  expect(calls('stage').map((value) => (value.items as unknown[]).length)).toEqual([4, 1])
  expect(store.getBody.mock.calls).toEqual(pending.map((key) => [analysis, content(key).bodyRef]))
  const items = calls('stage').flatMap((value) => value.items as Array<Record<string, unknown>>)
  expect(items.map((item) => item.contentKey)).toEqual(pending)
  expect(items[0]).toEqual({ contentKey: 'b', sourceDigest, bodyBag: expect.any(Object) })
  expect(Object.keys(items[0].bodyBag as object)).toHaveLength(9)
})

it('已暂存完成的单元只重放提交，无正文单元也可提交', async () => {
  const { execution } = setup(['a'], [])
  await run()
  expect(calls('apply')).toEqual([execution])
  expect(store.getBody).not.toHaveBeenCalled()
  expect(calls('stage')).toEqual([])
})

it('拒绝已篡改的冻结清单，失败回调不带正文或凭据', async () => {
  setup(['a'])
  store.getManifest.mockResolvedValue('{"secret":"private"}')
  await expect(run()).rejects.toThrow('import_proof_invalid')
  expect(calls('stage')).toEqual([])
  expect(calls('apply')).toEqual([])
  expect(calls('fail')).toEqual([
    { ...unit, instanceId: event.instanceId, errorCode: 'import_proof_invalid', retryable: false },
  ])
})

it('正文摘要不符时只暂存失败诊断，禁止提交', async () => {
  setup(['a'])
  store.getBody.mockResolvedValue([{ type: 'p', children: [{ text: 'private' }] }])
  await expect(run()).rejects.toThrow('import_job_not_ready')
  expect(calls('stage')[0].items).toEqual([
    {
      contentKey: 'a',
      sourceDigest,
      failed: { code: 'body_digest_mismatch', message: '正文摘要不符', stage: 'validation' },
    },
  ])
  expect(calls('apply')).toEqual([])
})

it('上传授权图片后按稳定引用发布，原图不进入暂存 JSON', async () => {
  const rebuild = vi.spyOn(references, 'rebuildReferences')
  const { execution, asset, bytes } = setup(
    ['a'],
    ['a'],
    {
      a: { assets: {}, links: [] },
    },
    true,
  )
  await run()
  expect(uploadAsset).toHaveBeenCalledWith(
    {
      ...execution,
      targetKey: 'docs',
      contentKey: 'a',
      assetKey: 'diagram',
    },
    bytes.buffer,
    asset.digest,
  )
  expect(vi.mocked(uploadAsset).mock.invocationCallOrder[0]).toBeLessThan(
    rebuild.mock.invocationCallOrder[0],
  )
  expect(rebuild).toHaveBeenCalledWith(expect.any(Array), {
    assets: { diagram: 'asset_authorized' },
    links: [],
  })
  rebuild.mockRestore()
  expect(JSON.stringify(calls('stage'))).toContain('asset_authorized')
  expect(JSON.stringify(calls('stage'))).not.toContain('assetKey')
})

it('图片回执与冻结授权引用不同，阻止正文及提交', async () => {
  setup(['a'], ['a'], { a: { assets: { diagram: 'asset_authorized' }, links: [] } }, true)
  vi.mocked(uploadAsset).mockResolvedValue('asset_other')
  await expect(run()).rejects.toThrow('import_intent_conflict')
  expect(calls('stage')).toEqual([])
  expect(calls('apply')).toEqual([])
})

it('按 UTF-8 请求体大小拆批，单次不超过 6 MiB', async () => {
  setup(['a', 'b'])
  const publish = vi.spyOn(publisher, 'publishSource')
  const result = await publisher.publishSource('a', body)
  if (!('bodyBag' in result)) throw new Error('missing BodyBag')
  publish.mockResolvedValue({
    ...result,
    bodyBag: { ...result.bodyBag, html: '文'.repeat(1100000) },
  })
  try {
    await run()
    expect(calls('stage')).toHaveLength(2)
    for (const request of calls('stage')) {
      expect(Buffer.byteLength(JSON.stringify(request))).toBeLessThanOrEqual(6 * 1024 * 1024)
    }
  } finally {
    publish.mockRestore()
  }
})

it('提交响应丢失时不发送失败回调', async () => {
  setup([])
  const original = transport.getMockImplementation()!
  transport.mockImplementation((path, input) =>
    path === 'apply' ? Promise.reject(new TypeError('lost response')) : original(path, input),
  )
  await expect(run()).rejects.toThrow('lost response')
  expect(calls('fail')).toEqual([])
  expect(calls('apply')).toHaveLength(1)
})

it('预览消费尚未发生时，按同一冻结版本校验并补存计划', async () => {
  setup(['a'])
  await run()
  const frozen = calls('plan')[0]
  expect(frozen).toEqual({ jobId: unit.jobId, planRevision: unit.planRevision })
  expect(store.putReview).toHaveBeenCalledExactlyOnceWith(
    unit.jobId,
    unit.planRevision,
    expect.any(String),
  )
  expect(store.putReview.mock.invocationCallOrder[0]).toBeLessThan(
    store.getBody.mock.invocationCallOrder[0],
  )
  expect(calls('apply')).toHaveLength(1)
})

it.each(['import_attempt_stale', 'import_forbidden'])(
  '旧版本或撤权 %s 不补存计划',
  async (code) => {
    setup(['a'])
    const original = transport.getMockImplementation()!
    transport.mockImplementation((path, input) =>
      path === 'plan' ? Promise.reject(new CallbackError(code, false)) : original(path, input),
    )
    await expect(run()).rejects.toThrow(code)
    expect(store.putReview).not.toHaveBeenCalled()
    expect(calls('stage')).toEqual([])
    expect(calls('apply')).toEqual([])
    expect(calls('fail')).toEqual([])
  },
)

it('原图异文不能上传或暂存', async () => {
  setup(['a'], ['a'], { a: { assets: {}, links: [] } }, true)
  bucket.get.mockResolvedValue({
    size: 3,
    arrayBuffer: async () => new Uint8Array([3, 2, 1]).buffer,
  })
  await expect(run()).rejects.toThrow('import_intent_conflict')
  expect(uploadAsset).not.toHaveBeenCalled()
  expect(calls('stage')).toEqual([])
  expect(calls('apply')).toEqual([])
})

it('提交响应丢失后原步骤重放同一请求', async () => {
  const { execution } = setup([])
  const original = transport.getMockImplementation()!
  let lost = true
  transport.mockImplementation((path, input) => {
    if (path === 'apply' && lost) {
      lost = false
      throw new TypeError('lost response')
    }
    return original(path, input)
  })
  const retryStep = {
    do: async (_name: string, action: () => Promise<unknown>) => {
      try {
        return await action()
      } catch (error) {
        if (error instanceof TypeError) return action()
        throw error
      }
    },
  } as WorkflowStep
  await runImportApply(event, retryStep, bucket as unknown as R2Bucket)
  expect(calls('apply')).toEqual([execution, execution])
  expect(calls('fail')).toEqual([])
})

it('授权目标重建后保留正文锚点，不将锚点放进来源身份', async () => {
  const target = { sourceCollectionKey: 'github', nodeKey: 'a', contentKey: 'a' }
  const href = '/home/doc?collection=docs&node=node-1'
  const linkedBody = [
    { type: 'p', children: [{ type: 'a', target, anchor: 'setup', children: [{ text: 'Go' }] }] },
  ]
  setup(['a'], ['a'], { a: { assets: {}, links: [{ ...target, href }] } }, false, linkedBody)
  await run()
  const item = (calls('stage')[0].items as Array<{ bodyBag: { json: string } }>)[0]
  expect(JSON.parse(item.bodyBag.json)[0].children[0]).toEqual({
    type: 'a',
    url: href + '#setup',
    children: [{ text: 'Go' }],
  })
})

it('按引用者的来源集合解析同名正文，保留授权目标及锚点', async () => {
  const body = [
    {
      type: 'p',
      children: [
        { type: 'a', target: { contentKey: 'a' }, anchor: 'setup', children: [{ text: 'Go' }] },
      ],
    },
  ]
  const href = '/home/doc?collection=docs&node=node-1'
  setup(
    ['a'],
    ['a'],
    {
      a: {
        sourceCollectionKey: 'desktop',
        assets: {},
        links: [
          {
            contentKey: 'a',
            sourceCollectionKey: 'cloud',
            nodeKey: 'node-2',
            href: '/home/doc?collection=cloud&node=node-2',
          },
          { contentKey: 'a', sourceCollectionKey: 'desktop', nodeKey: 'node-1', href },
        ],
      },
    },
    false,
    body,
  )
  await run()
  const item = (calls('stage')[0].items as Array<{ bodyBag: { json: string } }>)[0]
  expect(JSON.parse(item.bodyBag.json)[0].children[0].url).toBe(href + '#setup')
})
