import assert from 'node:assert/strict'
import { mkdtemp, readFile, realpath, rm, symlink, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import path from 'node:path'
import test from 'node:test'

import { databaseTargetForEnvironment } from './database-ownership.ts'
import {
  runScenarioRuntimeProfile,
  scenarioRuntimeAuthority,
  scenarioRuntimeEnvironment,
} from './scenario-runtime-profile.ts'
import { ServiceEnvironmentStore } from './service-environment.ts'
import { SERVICE_DEFINITIONS } from './services.ts'

const id = '0123456789abcdef'
async function fixture(t: { after: (fn: () => Promise<unknown>) => void }) {
  const root = await realpath(await mkdtemp(path.join(tmpdir(), 'hub-scenario-profile-')))
  t.after(() => rm(root, { recursive: true, force: true }))
  const registered = { root, worktreeId: id, role: 'secondary' as const, slug: 'scenario-proof' }
  const identity = { root, worktreeId: id, isMainWorktree: false }
  const database = databaseTargetForEnvironment(registered, 'dev')
  const requested: boolean[] = []
  const authority = async (_root: string, requireDatabase: boolean) => {
    requested.push(requireDatabase)
    return scenarioRuntimeAuthority(identity, registered, database)
  }
  const phoenix = structuredClone(SERVICE_DEFINITIONS.find((s) => s.id === 'phoenix')!)
  Object.assign(phoenix.localEnvironment!.env!, {
    DB_NAME: database.database,
    DB_HOST: database.hostname,
    DB_PORT: String(database.port),
  })
  return {
    root,
    registered,
    identity,
    database,
    authority,
    requested,
    phoenix,
    file: path.join(root, 'local/dev-hub/config/scenario-runtime.json'),
  }
}

test('固定profile只供已核验secondary Phoenix，下次启动生效且可完全重置', async (t) => {
  const f = await fixture(t)
  const defaults = structuredClone(SERVICE_DEFINITIONS)
  assert.equal(
    (await runScenarioRuntimeProfile(['status'], f.root, {}, f.authority)).enabled,
    false,
  )
  assert.deepEqual(await scenarioRuntimeEnvironment(f.phoenix, f.root, {}, f.authority), {})
  const enabled = await runScenarioRuntimeProfile(['enable'], f.root, {}, f.authority)
  assert.equal(enabled.database, f.database.database)
  const env = await scenarioRuntimeEnvironment(f.phoenix, f.root, {}, f.authority)
  assert.equal(env.EVENT_HUB_LIVE_TOPICS, 'true')
  assert.equal(env.SEARCH_WRITER_ENVIRONMENT, 'isolated')
  assert.equal(env.ALGOLIA_APPLICATION_ID, 'isolated')
  assert.equal(env.EVENT_HUB_LIVE_SCOPES, 'direct_mentions,post_subscriptions,search,interaction')
  assert.deepEqual(
    await scenarioRuntimeEnvironment({ ...f.phoenix, id: 'auth' }, f.root, {}, f.authority),
    {},
  )
  assert.deepEqual(f.requested, [false, true, true])
  await assert.rejects(
    () =>
      new ServiceEnvironmentStore([f.phoenix], f.root).update('phoenix', {
        EVENT_HUB_LIVE_TOPICS: 'true',
      }),
    /not an editable/,
  )
  assert.equal(
    (await runScenarioRuntimeProfile(['disable'], f.root, {}, f.authority)).enabled,
    false,
  )
  assert.deepEqual(await scenarioRuntimeEnvironment(f.phoenix, f.root, {}, f.authority), {})
  assert.deepEqual(SERVICE_DEFINITIONS, defaults)
})

test('主环境、非本checkout/生产/测试库和非回环目标一律拒绝', async (t) => {
  const f = await fixture(t)
  for (const [identity, registered, database] of [
    [{ ...f.identity, isMainWorktree: true }, f.registered, f.database],
    [f.identity, { ...f.registered, role: 'primary' as const }, f.database],
    [f.identity, { ...f.registered, worktreeId: '1111111111111111' }, f.database],
    [f.identity, f.registered, { ...f.database, database: 'groupher_server_dev' }],
    [f.identity, f.registered, { ...f.database, purpose: 'test' as const }],
    [f.identity, f.registered, { ...f.database, hostname: 'database.example' }],
  ] as const)
    assert.throws(() => scenarioRuntimeAuthority(identity, registered, database))
  for (const env of [{ CI: 'true' }, { NODE_ENV: 'production' }])
    await assert.rejects(() => runScenarioRuntimeProfile(['enable'], f.root, env, f.authority))
  await assert.rejects(
    () =>
      runScenarioRuntimeProfile(['enable', 'SEARCH_WRITER_GENERATION=99'], f.root, {}, f.authority),
    /Usage/,
  )
})

test('已保存profile的目标漂移、任意env注入、symlink和服务目标错配均失败关闭', async (t) => {
  const f = await fixture(t)
  await runScenarioRuntimeProfile(['enable'], f.root, {}, f.authority)
  const original = await readFile(f.file, 'utf8')
  const changed = JSON.parse(original)
  changed.database.database = 'groupher_server_dev'
  await writeFile(f.file, JSON.stringify(changed))
  await assert.rejects(
    () => scenarioRuntimeEnvironment(f.phoenix, f.root, {}, f.authority),
    /drift/,
  )
  await writeFile(f.file, JSON.stringify({ ...JSON.parse(original), env: { ARBITRARY: 'value' } }))
  await assert.rejects(
    () => scenarioRuntimeEnvironment(f.phoenix, f.root, {}, f.authority),
    /manifest/,
  )
  await writeFile(f.file, original)
  const mismatched = structuredClone(f.phoenix)
  mismatched.localEnvironment!.env!.DB_NAME = 'groupher_server_dev'
  await assert.rejects(
    () => scenarioRuntimeEnvironment(mismatched, f.root, {}, f.authority),
    /target/,
  )
  await rm(f.file)
  const outside = path.join(f.root, 'outside.json')
  await writeFile(outside, original)
  await symlink(outside, f.file)
  await assert.rejects(
    () => scenarioRuntimeEnvironment(f.phoenix, f.root, {}, f.authority),
    /profile file/,
  )
})
