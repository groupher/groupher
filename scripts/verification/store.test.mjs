import { afterEach, test, expect } from 'bun:test'
import fs from 'node:fs'
import { tmpdir } from 'node:os'
import path from 'node:path'
import { spawn } from 'node:child_process'
import { freezePlan } from './plan.mjs'
import { openStore } from './store.mjs'

const roots = []
function setup(options) {
  const root = fs.mkdtempSync(path.join(fs.realpathSync(tmpdir()), 'verification-'))
  roots.push(root)
  return { root, store: openStore(root, options) }
}

afterEach(() => {
  for (const root of roots.splice(0)) fs.rmSync(root, { recursive: true, force: true })
})

function plan(overrides = {}) {
  return freezePlan({
    version: 1,
    workspaceId: 'ws',
    mode: 'workspace',
    source: 'local',
    scope: 'targeted',
    baseCommit: 'a'.repeat(40),
    candidateCommit: 'b'.repeat(40),
    workspaceDigest: 'c'.repeat(64),
    tools: {},
    policy: {},
    environment: {},
    sampling: {},
    resources: [],
    producers: [
      {
        producerId: 'sql',
        runner: 'sql',
        shard: 1,
        side: 'candidate',
        native: { workflow: 'local', run: 'local', job: 'sql', attempt: 1 },
        required: true,
        maxRetries: 0,
        cleanupRequired: true,
        items: [],
      },
    ],
    ...overrides,
  })
}

function finish(store, bind, cleanupPending = false, references = []) {
  const result = { state: 'finished', verdict: 'failed', cleanupPending }
  store.publish(bind, { snapshot: result, result, evidence: { reports: [], references } })
}

test('独立运行、展示字段过滤和只读事件路径', () => {
  const { store } = setup()
  expect(() => store.create(plan(), { label: 'secret\n' })).toThrow()
  expect(() => store.create(plan(), { label: 'a'.repeat(65) })).toThrow()
  const first = store.create(plan(), { label: 'secret key', initiator: 'other' })
  const second = store.create(plan(), { label: '评论检查', initiator: 'cli' })
  expect(first.verificationId).not.toBe(second.verificationId)
  expect(store.read(first).manifest.label).toBeUndefined()
  expect(store.read(first).manifest.initiator).toBe('unknown')
  expect(store.read(second).manifest.label).toBe('评论检查')
  expect(store.read(first).snapshot).toBeNull()
  const file = store.eventsPath(first, 'sql')
  expect(fs.existsSync(file)).toBe(false)
  expect(() => store.eventsPath(first, '../sql')).toThrow()
  expect(() => store.read({ ...first, workspaceId: 'other' })).toThrow()
  expect(() => store.read({ ...first, verificationId: '..' })).toThrow()
})

test('检查点恢复、封存、缺快照和证据篡改', () => {
  const { store, root } = setup()
  const bind = store.create(plan())
  const snapshot = { state: 'running', verdict: 'incomplete', cleanupPending: false }
  store.publish(bind, { snapshot, evidence: { reports: [] } })
  expect(openStore(root).read(bind).snapshot).toEqual(snapshot)
  finish(store, bind)
  expect(() => store.publish(bind, { snapshot })).toThrow()
  const dir = path.join(root, bind.verificationId, 'attempts/1')
  fs.unlinkSync(path.join(dir, 'snapshot.json'))
  expect(store.read(bind).result.verdict).toBe('failed')
  expect(store.read(bind).snapshot).toBeNull()
  const file = path.join(dir, 'evidence.json')
  fs.writeFileSync(file, fs.readFileSync(file, 'utf8').replace('reports', 'records'))
  expect(() => store.read(bind)).toThrow()
})

test('独占资源与整轮重试只允许同计划、同请求重放', () => {
  const { store } = setup()
  const input = plan({
    resources: [{ id: 'db', owner: 'sql', isolation: 'exclusive', cleanupRequired: true }],
  })
  const first = store.create(input)
  expect(() => store.create(input)).toThrow()
  expect(() => store.retry(first, 'one', input)).toThrow()
  finish(store, first)
  expect(() => store.retry(first, 'one', plan())).toThrow()
  const second = store.retry(first, 'one', input)
  expect(second.attempt).toBe(2)
  expect(store.retry(first, 'one', input)).toEqual(second)
  expect(() => store.retry(first, 'two', input)).toThrow()
  expect(store.read(first).result.verdict).toBe('failed')
  expect(store.read(second).result).toBeNull()
})

test('跨进程竞争只分配一次，重复请求返回同一个尝试', async () => {
  const { store, root } = setup()
  const bind = store.create(plan())
  finish(store, bind)
  const script = `
    import { openStore } from ${JSON.stringify(new URL('./store.mjs', import.meta.url).href)}
    const store = openStore(${JSON.stringify(root)})
    const bind = ${JSON.stringify(bind)}
    try {
      console.log(JSON.stringify(store.retry(bind, process.argv[1], store.read(bind).plan)))
    } catch (error) {
      console.log(error.message)
    }
  `
  const replies = await Promise.all(
    ['one', 'one', 'two'].map(
      (request) =>
        new Promise((resolve, reject) => {
          const child = spawn(process.execPath, ['-e', script, request])
          let output = ''
          child.stdout.on('data', (data) => {
            output += data
          })
          child.on('error', reject)
          child.on('close', (code) =>
            code === 0 ? resolve(output.trim()) : reject(new Error('child failed')),
          )
        }),
    ),
  )
  expect(replies[0]).toBe(replies[1])
  expect(replies[0]).not.toBe(replies[2])
  expect(
    replies
      .filter((reply) => reply.startsWith('{'))
      .every((reply) => JSON.parse(reply).attempt === 2),
  ).toBe(true)
  expect(replies.filter((reply) => reply.startsWith('{')).length).toBeGreaterThan(0)
})

test('拒绝链接、超限文件和不安全目录', () => {
  const { store, root } = setup()
  const bind = store.create(plan())
  const dir = path.join(root, bind.verificationId)
  const events = path.join(dir, 'attempts/1/events')
  fs.rmdirSync(events)
  fs.symlinkSync(root, events)
  expect(() => store.eventsPath(bind, 'sql')).toThrow()
  expect(() => openStore(root, { maxFileBytes: 10 }).read(bind)).toThrow()
  const file = path.join(dir, 'plan.json')
  fs.renameSync(file, file + '.original')
  fs.symlinkSync(file + '.original', file)
  expect(() => store.read(bind)).toThrow()
  expect(() => openStore(events)).toThrow()
})

test('保留期与容量回收保护活动、待清理及引用记录', () => {
  const { store, root } = setup({ retentionMs: 0 })
  const active = store.create(plan())
  const pending = store.create(plan())
  finish(store, pending, true)
  const referenced = store.create(plan())
  finish(store, referenced)
  const owner = store.create(plan())
  finish(store, owner, false, [referenced.verificationId])
  const expired = store.create(plan())
  finish(store, expired)
  expect(new Set(store.gc().removed)).toEqual(
    new Set([expired.verificationId, owner.verificationId]),
  )
  expect(store.read(active).result).toBeNull()
  expect(store.read(pending).result.cleanupPending).toBe(true)
  expect(store.read(referenced).result.verdict).toBe('failed')
  const limited = openStore(root, { maxBytes: 1 })
  expect(limited.gc().removed).toEqual([referenced.verificationId])
  expect(() => limited.create(plan())).toThrow()
})

test('保存超限不发布半成品', () => {
  const { store, root } = setup({ maxFileBytes: 2048 })
  const bind = store.create(plan())
  expect(() =>
    store.publish(bind, { evidence: { reports: [], payload: 'x'.repeat(3000) } }),
  ).toThrow()
  expect(store.read(bind).evidence).toBeNull()
  expect(() => openStore(root, { maxBytes: 1 }).create(plan())).toThrow()
  expect(fs.readdirSync(root)).toEqual([bind.verificationId])
})

test('死亡进程的锁及临时文件可恢复，已发布尝试保持只读', () => {
  const { root, store } = setup()
  const bind = store.create(plan())
  finish(store, bind)
  const owner = path.join(root, '.lock', '2147483647-00000000-0000-0000-0000-000000000000')
  fs.mkdirSync(owner, { recursive: true, mode: 0o700 })
  fs.writeFileSync(path.join(owner, '.tmp-test'), 'partial')
  expect(store.read(bind).result.verdict).toBe('failed')
  expect(store.retry(bind, 'retry', plan()).attempt).toBe(2)
  expect(fs.existsSync(owner)).toBe(false)
})

test('运行容量包含首轮尝试元数据，读者忽略未发布的重试', () => {
  const { root, store } = setup()
  const bind = store.create(plan())
  const dir = path.join(root, bind.verificationId)
  const maxBytes = ['manifest.json', 'plan.json'].reduce(
    (bytes, name) => bytes + fs.statSync(path.join(dir, name)).size,
    0,
  )
  const limited = setup({ maxBytes })
  expect(() => limited.store.create(plan())).toThrow()
  expect(fs.readdirSync(limited.root)).toEqual([])
  const staging = path.join(
    root,
    '.lock',
    process.pid + '-00000000-0000-0000-0000-000000000000',
    '.stage-test',
  )
  fs.mkdirSync(staging, { recursive: true, mode: 0o700 })
  expect(store.read(bind).result).toBeNull()
  expect(store.eventsPath(bind, 'sql')).toContain('attempts/1/events')
})

test('同一原生 local/1 在不同进程独立启动时拥有不同运行目录', async () => {
  const { root, store } = setup()
  const input = plan()
  const script = `
    import { openStore } from ${JSON.stringify(new URL('./store.mjs', import.meta.url).href)}
    const store=openStore(${JSON.stringify(root)})
    console.log(JSON.stringify(store.create(${JSON.stringify(input)})))
  `
  const start = () =>
    new Promise((resolve, reject) => {
      const child = spawn(process.execPath, ['-e', script])
      let output = ''
      child.stdout.on('data', (data) => (output += data))
      child.on('error', reject)
      child.on('close', (code) =>
        code === 0 ? resolve(JSON.parse(output)) : reject(new Error('创建运行失败')),
      )
    })
  const [a, b] = await Promise.all([start(), start()])
  expect(a.verificationId).not.toBe(b.verificationId)
  expect(a.attempt).toBe(1)
  expect(b.attempt).toBe(1)
  expect(store.read(a).plan.planDigest).toBe(store.read(b).plan.planDigest)
})
