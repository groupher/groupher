import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { randomUUID } from 'node:crypto'
import { mkdir, mkdtemp, readdir, realpath, rm, symlink, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import path from 'node:path'
import { test, type TestContext } from 'node:test'

import { createCheckoutClaim } from '../checkout-claim.ts'
import { processStartTime } from '../hub-process.ts'
import { resolveCheckout } from '../worktree-identity.ts'
import { bindRegisteredHub } from './binding.ts'

async function fixture(t: TestContext) {
  const base = await realpath(await mkdtemp(path.join(tmpdir(), 'hub-binding-')))
  const original = globalThis.fetch
  t.after(async () => {
    globalThis.fetch = original
    await rm(base, { recursive: true, force: true })
  })
  const root = path.join(base, 'private-checkout')
  const directory = path.join(base, 'registry')
  await mkdir(directory)
  execFileSync('git', ['init', '-q', root])
  const { worktreeId, commonDir } = await resolveCheckout(root)
  const claimToken = await createCheckoutClaim(root, worktreeId)
  const environment = {
    root,
    commonDir,
    worktreeId,
    claimToken,
    slug: 'private-name',
    role: 'primary',
    createdAt: new Date().toISOString(),
  }
  const run = {
    instanceId: randomUUID(),
    mode: 'full',
    phase: 'running',
    port: 4312,
    pid: process.pid,
    starterPid: process.pid,
    deadline: new Date().toISOString(),
    processStartedAt: await processStartTime(process.pid),
  }
  const apiOrigin = 'http://127.0.0.1:4312'
  const identity = {
    repoRoot: root,
    apiOrigin,
    apiVersion: 1,
    role: environment.role,
    mode: run.mode,
    instanceId: run.instanceId,
  }
  const snapshot = { services: [{ id: 'api' }], metrics: [] }
  const calls: string[] = []
  const register = (runs: Record<string, unknown> = { [worktreeId]: run }) =>
    writeFile(
      path.join(directory, 'registry.json'),
      JSON.stringify({ version: 1, environments: [environment], runs }),
    )
  await writeFile(
    path.join(directory, 'primary.json'),
    JSON.stringify({ version: 1, root, commonDir, claimToken }),
  )
  await register()
  const responses = {
    identity: () => Response.json(identity),
    services: async () => Response.json(snapshot),
  }
  globalThis.fetch = (async (url, options) => {
    calls.push(String(url))
    assert.equal(options?.method, 'GET')
    assert.equal(options?.redirect, 'manual')
    if (url === apiOrigin + '/api/identity') return responses.identity()
    assert.equal(url, apiOrigin + '/api/services')
    return responses.services()
  }) as typeof fetch
  const bind = (host = root) => bindRegisteredHub(host, directory)
  return {
    base,
    root,
    directory,
    run,
    identity,
    snapshot,
    calls,
    register,
    responses,
    bind,
    worktreeId,
    apiOrigin,
  }
}

test('读取完整快照，前后核验身份且无登记锁', async (t) => {
  const f = await fixture(t)
  const hub = await f.bind()
  assert.equal(hub.workspaceId, f.worktreeId)
  assert.match(hub.workspace, /^workspace-[a-f0-9]{8}$/)
  assert.deepEqual(await hub.read(), { state: 'live', services: f.snapshot })
  assert.deepEqual(
    f.calls,
    ['identity', 'services', 'identity'].map((key) => f.apiOrigin + '/api/' + key),
  )
  assert.deepEqual((await readdir(f.directory)).sort(), ['primary.json', 'registry.json'])
})

test('同端口换实例，拒绝读取且登记消失后仍锁定', async (t) => {
  const f = await fixture(t)
  const hub = await f.bind()
  f.run.instanceId = randomUUID()
  await f.register()
  assert.deepEqual(await hub.read(), { state: 'instance_conflict' })
  await f.register({})
  assert.deepEqual(await hub.read(), { state: 'instance_conflict' })
  assert.deepEqual(f.calls, [])
})

test('读服务期间登记换实例，丢弃快照', async (t) => {
  const f = await fixture(t)
  const hub = await f.bind()
  f.responses.services = async () => {
    f.run.instanceId = randomUUID()
    await f.register()
    return Response.json(f.snapshot)
  }
  assert.deepEqual(await hub.read(), { state: 'instance_conflict' })
  assert.equal(f.calls.length, 2)
})

test('读后发现远端换 checkout，丢弃快照', async (t) => {
  const f = await fixture(t)
  const hub = await f.bind()
  f.responses.services = async () => {
    f.identity.repoRoot = f.base
    return Response.json(f.snapshot)
  }
  assert.deepEqual(await hub.read(), { state: 'instance_conflict' })
})

test('宿主链接改指其他 checkout，拒绝访问', async (t) => {
  const f = await fixture(t)
  const link = path.join(f.base, 'host')
  await symlink(f.root, link)
  const hub = await f.bind(link)
  await rm(link)
  await symlink(f.base, link)
  assert.deepEqual(await hub.read(), { state: 'instance_conflict' })
  assert.deepEqual(f.calls, [])
})

test('协议、授权、重定向错误均禁止降级离线', async (t) => {
  const f = await fixture(t)
  for (const [response, state] of [
    [() => Response.json({ ...f.identity, apiVersion: 2 }), 'protocol_mismatch'],
    [() => new Response(null, { status: 403 }), 'unauthorized'],
    [() => Response.redirect('https://example.invalid'), 'protocol_mismatch'],
  ] as const) {
    const hub = await f.bind()
    f.responses.identity = response
    assert.deepEqual(await hub.read(), { state })
    f.responses.identity = () => {
      throw new Error('offline')
    }
    assert.deepEqual(await hub.read(), { state })
  }
  assert.equal(f.calls.length, 3)
})

test('已登记端口与其他工作树冲突时拒绝请求', async (t) => {
  const f = await fixture(t)
  const hub = await f.bind()
  await f.register({ [f.worktreeId]: f.run, other: { ...f.run, instanceId: randomUUID() } })
  assert.deepEqual(await hub.read(), { state: 'instance_conflict' })
  assert.deepEqual(f.calls, [])
})

test('仅已核验登记且无实例时允许离线，禁止自动接管', async (t) => {
  const f = await fixture(t)
  await f.register({})
  const hub = await f.bind()
  assert.deepEqual(await hub.read(), { state: 'offline' })
  await f.register()
  assert.deepEqual(await hub.read(), { state: 'instance_conflict' })
  assert.deepEqual(f.calls, [])
})

test('凭据被替换或越树时拒绝访问', async (t) => {
  const f = await fixture(t)
  const hub = await f.bind()
  const file = path.join(f.root, 'local/dev-hub/config/checkout-claim.json')
  await rm(file)
  await symlink(path.join(f.directory, 'primary.json'), file)
  assert.deepEqual(await hub.read(), { state: 'instance_conflict' })
  assert.deepEqual(f.calls, [])
})
